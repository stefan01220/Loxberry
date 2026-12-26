#!/usr/bin/env perl
# get_throttled of the Raspberry Pi and the cpu temperature in healthcheck.pl and watchdog_cron.pl
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $dir;

BEGIN {
	# Config and logs of this test go to a disposable LoxBerry folder
	$dir = tempdir( CLEANUP => 1 );
	make_path( "$dir/config/system", "$dir/log/system" );
	$ENV{LBHOMEDIR} = $dir;
}
use lib "$FindBin::Bin/..";
use LoxBerry::System;

is( $lbhomedir, $dir, 'test uses its own LoxBerry folder' ) or BAIL_OUT('would touch the real logs');

my $sysfile = '/sys/devices/platform/soc/soc:firmware/get_throttled';
my $throttled = "$dir/get_throttled";
my $sensor = "$dir/temp";
my $sbin = "$FindBin::Bin/../../../sbin";

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die $!;
	print $fh $content;
	close $fh;
}

sub content {
	my ($file) = @_;
	open( my $fh, '<', $file ) or die "$file: $!";
	local $/;
	return <$fh>;
}

# The scripts read the files of this test instead of the ones of the kernel
sub source {
	my ($script) = @_;
	my $source = content("$sbin/$script");
	ok( $source =~ s/\Q$sysfile\E/$throttled/g, "$script reads get_throttled" );
	return $source;
}

# healthcheck.pl starts working when it is loaded, so take only the functions
my $healthcheck = source('healthcheck.pl');
for my $name (qw(check_cputemp check_voltage)) {
	my ($function) = $healthcheck =~ /^(sub $name\s*\{.*?^\})/ms;
	ok( $function, "$name found" ) or next;
	no strict;
	no warnings;
	eval "$function; 1" or die $@;
}
put( "$dir/watchdog_cron.pl", source('watchdog_cron.pl') );

sub setup {
	my ( $value, $temp ) = @_;
	put( "$dir/config/system/general.json", qq({"Watchdog":{"Logging":"true","Maxtemp":"85","Tempsensor":"$sensor"}}) );
	unlink( $throttled, $sensor, "$dir/log/system/watchdogdata.log" );
	put( $throttled, "$value\n" ) if defined $value;
	put( $sensor, $temp * 1000 . "\n" ) if defined $temp;
}

# Numbers of the bits which are named in a message
sub bits { return join ',', $_[0] =~ /\((\d+)\)/g }

# Value of the kernel, bits in the voltage check, bits in the watchdog log, soft temperature limit
my @values = (
	[ '0',     '',         '',                    0 ],
	[ '50000', '16,18',    '16,18',               0 ],
	[ '50005', '0,2',      '0,2,16,18',           0 ],
	[ '80008', '',         '3,19',                1 ],
	[ 'a0000', '17',       '17,19',               1 ],
	[ 'd0000', '16,18',    '16,18,19',            1 ],
	[ 'e0008', '17,18',    '3,17,18,19',          1 ],
	[ 'f000f', '0,1,2',    '0,1,2,3,16,17,18,19', 1 ],
	[ 'f0000', '16,17,18', '16,17,18,19',         1 ],
);

for my $case (@values) {
	my ( $value, $voltagebits, $logbits, $softlimit ) = @$case;
	setup( $value, 50 );

	my $voltage = check_voltage();
	is( bits( $voltage->{result} ), $voltagebits, "$value: voltage check names the right bits" );
	is( $voltage->{status}, $voltagebits eq '' ? 5 : 3, "$value: status of the voltage check" );

	my $temperature = check_cputemp();
	is( $temperature->{status}, $softlimit ? 4 : 5, "$value: status of the temperature check" );
	if ($softlimit) {
		like( $temperature->{result}, qr/\(19\)/, "$value: temperature check names the soft limit" );
		unlike( $temperature->{result}, qr/never reached/, "$value: and does not deny it" );
	} else {
		like( $temperature->{result}, qr/never reached/, "$value: soft limit was never reached" );
	}

	system( $^X, "-I$FindBin::Bin/..", "$dir/watchdog_cron.pl" );
	my ($line) = grep { !/CPU Temperature/ } split /\n/, content("$dir/log/system/watchdogdata.log");
	is( bits($line), $logbits, "$value: watchdog log names the right bits" );
	like( $line, $logbits eq '' ? qr/<OK>/ : qr/<ERROR>/, "$value: level in the watchdog log" );
}

# Other hardware without get_throttled
setup( undef, 50 );
is( check_voltage()->{status}, 6, 'other hardware: no voltage data' );
is( check_cputemp()->{status}, 5, 'other hardware: 50 degrees are fine' );
setup( undef, 80 );
my $hot = check_cputemp();
is( $hot->{status}, 3, 'other hardware: 80 of 85 degrees are an error' );
like( $hot->{result}, qr/NOT fine/, 'other hardware: message about the limit' );
unlike( $hot->{result}, qr/No data available/, 'other hardware: there is data' );
setup( undef, undef );
is( check_cputemp()->{status}, 6, 'other hardware: no sensor' );

# Raspberry above the limit of the watchdog
setup( '0', 80 );
$hot = check_cputemp();
is( $hot->{status}, 3, 'Raspberry: 80 of 85 degrees are an error' );
unlike( $hot->{result}, qr/This is fine/, 'Raspberry: not fine at the same time' );

done_testing();
