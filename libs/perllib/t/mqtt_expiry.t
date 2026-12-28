#!/usr/bin/env perl
# mqtt_set, mqtt_retain and mqtt_publish with an expiry time (#1751) in Perl, PHP and Python
# against a real Mosquitto, and against a broker that only knows MQTT 3.1.1.
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use IO::Socket::INET;
use JSON;
use POSIX ();
use Time::HiRes qw(sleep time);

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
my ($mosquitto) = grep { -x } qw(/usr/sbin/mosquitto /usr/bin/mosquitto);
plan skip_all => 'needs mosquitto and mosquitto_sub' if !$mosquitto or !-x '/usr/bin/mosquitto_sub';

# The AppArmor profile of /usr/sbin/mosquitto does not allow a configuration in /tmp
copy( $mosquitto, "$home/mosquitto" ) or die "$home/mosquitto: $!";
chmod 0755, ( $mosquitto = "$home/mosquitto" );

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs) );
my ( $user, $pass ) = ( 'loxberry', 'test-Pass 1' );
my @pids;
END { local $?; for (@pids) { kill 'KILL', $_; waitpid $_, 0; } }

sub write_file {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close $fh;
}

sub read_file {
	my ($file) = @_;
	open( my $fh, '<', $file ) or return '';
	local $/;
	return scalar(<$fh>) // '';
}

sub free_port { return IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1' )->sockport; }

sub config {
	my ( $port, $tlsport ) = @_;
	write_file( "$home/config/system/general.json", encode_json( {
		Base => { Version => '4.0.0', Lang => 'en' }, Timeserver => { Timezone => 'Europe/Berlin' }, Miniserver => {},
		Mqtt => { Uselocalbroker => 'true', Brokerhost => 'localhost', Brokerport => "$port", Brokeruser => $user, Brokerpass => $pass,
			Udpinport => '11884', Tlsenabled => $tlsport ? 'true' : 'false', Tlsport => $tlsport || 8883 },
	} ) );
}

# Calls are written as [ function, topic, value, expiry or undef ]
my %run = (
	Perl => sub {
		my $code = join '', map { my ( $f, $t, $v, $e ) = @$_; "LoxBerry::IO::$f('$t', '$v'" . ( defined $e ? ", { expiry => '$e' }" : '' ) . ');' } @_;
		return ( $^X, "-I$repo/libs/perllib", '-MLoxBerry::IO', '-e', $code );
	},
	PHP => sub {
		my $code = join '', map { my ( $f, $t, $v, $e ) = @$_; "$f('$t', '$v'" . ( defined $e ? ", ['expiry' => '$e']" : '' ) . ');' } @_;
		return ( 'php', '-d', "include_path=$repo/libs/phplib", '-r', "require 'loxberry_system.php'; require 'loxberry_io.php'; $code" );
	},
	Python => sub {
		my $code = join '; ', map { my ( $f, $t, $v, $e ) = @$_; "io.$f('$t', '$v'" . ( defined $e ? ", expiry='$e'" : '' ) . ')' } @_;
		return ( 'python3', '-c', "from loxberry import io; $code" );
	},
);

sub run {
	my ( $lang, @calls ) = @_;
	my @cmd = $run{$lang}->(@calls);
	local $ENV{LBHOMEDIR}  = $home;
	local $ENV{PYTHONPATH} = "$repo/libs/pythonlib";
	open( my $olderr, '>&', \*STDERR ) or die $!;
	open( STDERR, '>', "$home/stderr.log" ) or die $!;
	system(@cmd);
	open( STDERR, '>&', $olderr ) or die $!;
	return read_file("$home/stderr.log");
}

# Mosquitto with login, without and with TLS
my ( $port, $tlsport ) = ( free_port(), free_port() );
system("openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost -keyout $home/key.pem -out $home/cert.pem 2>/dev/null") == 0 or $tlsport = 0;
write_file( "$home/passwd", '' );
system( 'mosquitto_passwd', '-b', "$home/passwd", $user, $pass ) == 0 or die 'mosquitto_passwd';
write_file( "$home/mosquitto.conf", "per_listener_settings false\nallow_anonymous false\npassword_file $home/passwd\n" . ( $> ? '' : "user root\n" )
	. "listener $port 127.0.0.1\n" . ( $tlsport ? "listener $tlsport 127.0.0.1\ncertfile $home/cert.pem\nkeyfile $home/key.pem\n" : '' ) );
my $pid = fork() // die "fork: $!";
if ( !$pid ) { open( STDERR, '>', "$home/mosquitto.log" ); exec $mosquitto, '-c', "$home/mosquitto.conf"; }
push @pids, $pid;
for ( 1 .. 50 ) { last if IO::Socket::INET->new("127.0.0.1:$port"); sleep 0.1; }

# The retained messages of the broker: { topic => "value|remaining seconds" }
sub retained {
	open( my $sub, '-|', 'mosquitto_sub', '-V', '5', '-h', '127.0.0.1', '-p', $port, '-u', $user, '-P', $pass, '-t', 'exp/#', '-W', '1', '-F', '%t=%p|%E' ) or die $!;
	my %got = map { chomp; split /=/, $_, 2 } <$sub>;
	close $sub;
	return \%got;
}

# PHP: the connection for expiring values survives a pause as well (the broker closes it after 15 seconds)
config($port);
my $paused = fork() // die "fork: $!";
if ( !$paused ) {
	$ENV{LBHOMEDIR} = $home;
	open( STDERR, '>', "$home/pause.log" );
	exec 'php', '-d', "include_path=$repo/libs/phplib", '-r', "require 'loxberry_system.php'; require 'loxberry_io.php';"
		. "mqtt_retain('exp/pause/1', 'v', ['expiry' => 3600]); sleep(17); mqtt_retain('exp/pause/2', 'v', ['expiry' => 3600]);";
}
push @pids, $paused;
for ( 1 .. 50 ) { last if retained()->{'exp/pause/1'}; }

for my $mode ( 'plain', $tlsport ? 'tls' : () ) {
	config( $port, $mode eq 'tls' ? $tlsport : 0 );
	my %b = map { $_ => "exp/$mode/" . lc $_ } keys %run;
	for my $lang ( sort keys %run ) {
		run( $lang,
			[ 'mqtt_retain', "$b{$lang}/before", 'old way' ],
			[ 'mqtt_retain', "$b{$lang}/long",   'Grün 21,5 °C', 3600 ],
			[ 'mqtt_retain', "$b{$lang}/short",  'soon gone', 3 ],
			[ 'mqtt_retain', "$b{$lang}/again",  'soon gone', 3 ],
			[ 'mqtt_retain', "$b{$lang}/again",  'stays' ],
			[ 'mqtt_retain', "$b{$lang}/removed", 'x', 3600 ],
			[ 'mqtt_retain', "$b{$lang}/removed", '' ],
			[ 'mqtt_retain', "$b{$lang}/big",    'y' x 300, 3600 ],
			[ 'mqtt_publish', "$b{$lang}/live",  'not retained', 3600 ],
		);
	}
	my $sent = time;
	my $got  = retained();
	for my $lang ( sort keys %run ) {
		my $n = "$lang, $mode";
		is( $got->{"$b{$lang}/before"}, 'old way|', "$n: value without expiry" );
		like( $got->{"$b{$lang}/long"} // '', qr/^Grün 21,5 °C\|3[56]\d\d$/, "$n: value with expiry, UTF-8" );
		like( $got->{"$b{$lang}/big"} // '', qr/^y{300}\|3[56]\d\d$/, "$n: long value with expiry" );
		is( $got->{"$b{$lang}/again"}, 'stays|', "$n: a later value without expiry replaces it" );
		ok( !exists $got->{"$b{$lang}/removed"}, "$n: an empty value still deletes the topic" );
		ok( !exists $got->{"$b{$lang}/live"},    "$n: mqtt_publish does not retain" );
	}
	sleep 0.1 while time < $sent + 4;
	$got = retained();
	for my $lang ( sort keys %run ) {
		my $n = "$lang, $mode";
		ok( !exists $got->{"$b{$lang}/short"}, "$n: deleted by the broker after the expiry time" );
		ok( exists $got->{"$b{$lang}/again"} && exists $got->{"$b{$lang}/long"} && exists $got->{"$b{$lang}/before"}, "$n: the other values are still there" );
	}
}

# What is not a number of seconds is ignored, the value is sent
config($port);
for my $lang ( sort keys %run ) {
	my $t   = 'exp/invalid/' . lc $lang;
	my $err = run( $lang, map { [ 'mqtt_retain', "$t/$_->[0]", 'v', $_->[1] ] } [ 'text', '1h' ], [ 'negative', -5 ], [ 'huge', '4294967296' ], [ 'zero', 0 ], [ 'empty', '' ] );
	my $got = retained();
	is( join( ' ', map { $got->{"$t/$_"} // 'missing' } qw(text negative huge zero empty) ), 'v| v| v| v| v|', "$lang: values with an invalid expiry are sent without one" );
	my $count = () = $err =~ /is not a number of seconds/g;
	is( $count, 3, "$lang: and three of them are reported" );
}

# Further arguments of older scripts are not taken for an expiry time
for my $old ( [ Perl => [ $^X, "-I$repo/libs/perllib", '-MLoxBerry::IO', '-e', q{LoxBerry::IO::mqtt_retain('exp/old/perl', 'v', 1); LoxBerry::IO::mqtt_set('exp/old/perl2', 'v', 1, 1);} ] ],
	[ PHP => [ 'php', '-d', "include_path=$repo/libs/phplib", '-r', q{require 'loxberry_system.php'; require 'loxberry_io.php'; mqtt_retain('exp/old/php', 'v', true); mqtt_set('exp/old/php2', 'v', 1, 1);} ] ] ) {
	my ( $lang, $cmd ) = @$old;
	local $run{$lang} = sub { return @$cmd };
	run($lang);
	my ( $got, $t ) = ( retained(), 'exp/old/' . lc $lang );
	is( ( $got->{$t} // 'missing' ) . ( $got->{"${t}2"} // 'missing' ), 'v|v|', "$lang: additional arguments are ignored as before" );
}

waitpid $paused, 0;
like( retained()->{'exp/pause/2'} // '', qr/^v\|3[56]\d\d$/, 'PHP: value with expiry after a pause' );

# A broker without MQTT 5
my $old    = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1' ) or die $!;
my $oldlog = "$home/old.log";
$pid = fork() // die "fork: $!";
if ( !$pid ) {
	local $SIG{CHLD} = 'IGNORE';
	while (1) {
		my $c = $old->accept or next;
		next if fork();
		sysread( $c, my $connect, 4096 );
		my $level = ord substr $connect, 8, 1;
		syswrite $c, $level == 4 ? "\x20\x02\0\0" : "\x20\x02\0\x01";
		my $data = $connect;    # may contain the first values already
		if ( $level == 4 ) { while ( sysread( $c, $data, 4096, length $data ) ) { } }
		open( my $log, '>>', $oldlog );
		syswrite $log, "level=$level $data\n";
		POSIX::_exit(0);
	}
}
push @pids, $pid;
config( $old->sockport );
for my $lang ( sort keys %run ) {
	write_file( $oldlog, '' );
	my $err = run( $lang, [ 'mqtt_retain', 'exp/a', 'first', 60 ], [ 'mqtt_retain', 'exp/b', 'second', 60 ] );
	sleep 0.5;
	my $log = read_file($oldlog);
	ok( index( $log, "\x31\x0c\0\x05exp/afirst" ) >= 0 && index( $log, "\x31\x0d\0\x05exp/bsecond" ) >= 0, "$lang: old broker gets both values without expiry" );
	my $tries = () = $log =~ /level=5/g;
	my $told  = () = $err =~ /does not support MQTT 5/g;
	is( "$tries $told", '1 1', "$lang: MQTT 5 is tried and reported only once" );
}

done_testing();
