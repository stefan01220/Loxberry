#!/usr/bin/perl
# sbin/mqttfinderwatchdog.pl: starts a missing MQTT Finder, but not a disabled one.
# Runs a copy with the paths in /dev/shm replaced, and stand-ins for
# the Finder and for pgrep, which finds no running Finder.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Time::HiRes qw(sleep);

my $repo = "$FindBin::Bin/../../..";
my $home = tempdir( CLEANUP => 1 );
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs sbin bin) );

sub spew { my ( $f, $c ) = @_; open( my $fh, '>', $f ) or die "$f: $!"; print $fh $c; close $fh; }

open( my $in, '<', "$repo/sbin/mqttfinderwatchdog.pl" ) or die $!;
my $script = do { local $/; <$in> };
$script =~ s{/dev/shm/}{$home/}g;
spew( "$home/watchdog.pl", $script );
spew( "$home/sbin/mqttfinder.pl", "#!/bin/sh\necho x > $home/started\n" );
spew( "$home/bin/pgrep", "#!/bin/sh\nexit 1\n" );
chmod 0755, "$home/sbin/mqttfinder.pl", "$home/bin/pgrep";
$ENV{PATH} = "$home/bin:$ENV{PATH}";

sub started {
	my ($general) = @_;
	spew( "$home/config/system/general.json", $general );
	unlink "$home/started", "$home/mqttfinderwatchdog.laststart";
	local $ENV{LBHOMEDIR} = $home;
	system("'$^X' '-I$repo/libs/perllib' '$home/watchdog.pl' >/dev/null 2>&1");
	for ( 1 .. 20 ) { return 1 if ( -e "$home/started" ); last if ( !-e "$home/mqttfinderwatchdog.laststart" ); sleep 0.1; }
	return 0;
}

is( started('{"Mqtt":{"Finderdisabled":true}}'),   0, 'Finderdisabled true: not started' );
is( started('{"Mqtt":{"Finderdisabled":"1"}}'),    0, 'Finderdisabled "1": not started' );
is( started('{"Mqtt":{"Finderdisabled":false}}'),  1, 'Finderdisabled false: started' );
is( started('{"Mqtt":{"Finderdisabled":"false"}}'), 1, 'Finderdisabled "false": started' );
is( started('{"Mqtt":{}}'),                        1, 'no Finderdisabled: started' );
is( started('{"Base":{}}'),                        1, 'no Mqtt section: started' );
is( started('{"Mqtt":'),                           1, 'damaged general.json: started as before' );

done_testing();
