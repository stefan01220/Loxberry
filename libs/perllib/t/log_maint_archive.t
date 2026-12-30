#!/usr/bin/env perl
# logfiles_cleanup of log_maint.pl: a logfile is only emptied if its archive was written
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Find::Rule;
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $dir;

BEGIN {
	# All logfiles go to a disposable LoxBerry folder
	$dir = tempdir( CLEANUP => 1 );
	make_path( "$dir/log/system_tmpfs", "$dir/log/plugins/demo", "$dir/config/system", "$dir/data/system" );
	$ENV{LBHOMEDIR} = $dir;
}
use lib "$FindBin::Bin/..";
use LoxBerry::System;
use LoxBerry::Log;

is( $lbhomedir, $dir, 'test uses its own LoxBerry folder' ) or BAIL_OUT('would touch the real logs');

our ( $bins, $deletefactor1, $deletefactor2, $minfreespace1, $minfreespace2, $maxlogfiles, $keeplogfiles );

# log_maint.pl starts working when it is loaded, so take only the functions
open( my $src, '<', "$FindBin::Bin/../../../sbin/log_maint.pl" ) or die $!;
my $source = do { local $/; <$src> };
close $src;
for my $name (qw(truncate_logfile archive_logfile logfile_end logfiles_cleanup)) {
	my ($function) = $source =~ /^(sub $name\s*\{.*?^\})/ms;
	ok( $function, "$name found" ) or next;
	no strict;
	no warnings;
	eval "$function; 1" or die $@;
}

# Not part of this test: Apache, trimming by number, emergency housekeeping
{
	no warnings;
	eval 'sub is_protected { 0 } sub prelogcleanup {} sub postlogcleanup {} sub trim_logcount {} sub checkdisks { () } 1' or die $@;
}

my $mainlog = LoxBerry::Log->new( package => 'core', name => 'test', nofile => 1, loglevel => 7 );
my $logdir = "$dir/log/plugins/demo";

sub put {
	my ( $file, $content, $age ) = @_;
	open( my $fh, '>', $file ) or die $!;
	print $fh $content;
	close $fh;
	utime( time - $age * 86400, time - $age * 86400, $file ) if $age;
	return $file;
}

sub content {
	my ($file) = @_;
	open( my $fh, '<', $file ) or return '';
	local $/;
	return <$fh> // '';
}

sub tool {
	my ( $name, $script ) = @_;
	put( "$dir/$name", "#!/bin/sh\n$script\n" );
	chmod 0755, "$dir/$name";
	return "$dir/$name";
}

my $big = join '', map { sprintf( "%07d some log line with a bit of text\n", $_ ) } 1 .. 100000;
my $last = '0100000 some log line';

my %gzip = (
	works   => 'gzip',
	warning => tool( 'gzip-warning', 'gzip "$@"; exit 2' ),
	fails   => tool( 'gzip-fails', 'echo "No space left on device" >&2; exit 1' ),
);

for my $case (qw(works warning)) {
	$bins = { GZIP => $gzip{$case} };
	unlink glob("$logdir/*");
	my $size = put( "$logdir/size.log", $big );
	chmod 0640, $size;
	my $age = put( "$logdir/age.log", "old line\n", 40 );
	logfiles_cleanup();
	is( scalar(qx{gzip -dc "$size.gz"}), $big, "gzip $case: archive of the big log is complete" );
	is( ( stat("$size.gz") )[2] & 07777, 0640, "gzip $case: archive has the mode of the log" );
	like( content($size), qr/^<INFO> Loxberry Log Maintenance cleaned up logfile [^\n]*$/, "gzip $case: big log is emptied" );
	is( scalar(qx{gzip -dc "$age.gz"}), "old line\n", "gzip $case: archive of the old log is complete" );
	ok( -e $age && -z $age, "gzip $case: old log is emptied" );
}

$bins = { GZIP => $gzip{fails} };
unlink glob("$logdir/*");
my $size = put( "$logdir/size.log", $big );
my $age = put( "$logdir/age.log", "old line\n", 40 );
logfiles_cleanup();
my $rest = content($size);
like( $rest, qr/\Q$last\E[^\n]*\n\z/, 'gzip fails: big log still has its last line' );
like( $rest, qr/^<INFO> [^\n]+\n\d{7} some/, 'gzip fails: a note and then a complete line' );
cmp_ok( length($rest), '<', 1.1 * 1024 * 1024, 'gzip fails: big log is shortened, the space is free' );
is( content($age), "old line\n", 'gzip fails: old log is untouched' );
ok( !-e "$size.gz" && !-e "$age.gz", 'gzip fails: no archive' );

# The next run does not touch the shortened log, and archives the old one
$bins = { GZIP => $gzip{works} };
logfiles_cleanup();
is( content($size), $rest, 'next run: shortened log is untouched' );
is( scalar(qx{gzip -dc "$age.gz"}), "old line\n", 'next run: old log is archived' );

done_testing();
