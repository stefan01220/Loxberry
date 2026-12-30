#!/usr/bin/perl
# sbin/mqttfinder.pl: a value the Finder only knows as retained is marked with
# u = 1, because nobody knows when it was published. Runs the real functions of
# the Finder with the clock of this test.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);

my $script = "$FindBin::Bin/../../../sbin/mqttfinder.pl";
open( my $fh, '<', $script ) or die "$script: $!";
my $source = do { local $/; <$fh> };
close $fh;

# mqttfinder.pl starts working when it is loaded, so take only the functions
my $code = '';
for my $name (qw(received replay_sweep start_replay save_data restore_data)) {
	my ($function) = $source =~ /^(sub $name\s*\{.*?^\})/ms;
	$function or BAIL_OUT("$name not found in mqttfinder.pl");
	$code .= "$function\n";
}

{
	package Finder;
	use JSON;
	use Encode qw(decode encode);
	our ( %sendhash, %replayseen, $mqtt_data_received, $restored_broker );
	our ( $replay_pending, $replay_last, $replay_quiet_secs ) = ( 0, 0, 5 );
	our $mqtt     = { socket => 1 };
	our $brokerid = 'localhost:1883';
	our $datafile = tempdir( CLEANUP => 1 ) . '/mqttfinder.json';
	our $now      = 1_000_000;
	sub clock            { return $now }
	sub check_connection { }
	sub LOGOK            { }
	sub LOGINF           { }
	sub LOGWARN          { Test::More::diag(@_) }
	sub LOGERR           { Test::More::diag(@_) }
	sub tempdir          { return File::Temp::tempdir(@_) }

	$code =~ s/\bTime::HiRes::time\(\)/clock()/g;
	eval "$code; 1" or die $@;
}

sub live     { Finder::received( @_, 0 ) }
sub retained { Finder::received( @_, 1 ) }
sub entry    { return $Finder::sendhash{ $_[0] } || {} }
sub later    { $Finder::now += $_[0] }

my $start = $Finder::now;
retained( 'old',     '1' );
live( 'contact', 'closed' );
is( entry('old')->{u}, 1, 'first seen as retained: time unknown' );
is( entry('old')->{t}, $start, 'first seen as retained: t is the time it was seen' );
ok( !exists entry('contact')->{u}, 'live message: time known' );

# The Finder connects again, the broker repeats everything
later(100);
Finder::start_replay();
retained( 'old',     '1' );
retained( 'contact', 'closed' );
is( entry('old')->{u}, 1, 'repeated by the broker: still unknown' );
ok( !exists entry('contact')->{u}, 'live value repeated by the broker: still known' );
is( entry('contact')->{t}, $start, 'live value repeated by the broker: time stays' );
later(10);
Finder::replay_sweep();
is( entry('old')->{u}, 1, 'after the replay: still unknown' );

# Changed while the Finder was not connected
retained( 'contact', 'open' );
is( entry('contact')->{u}, 1, 'other retained value: time unknown' );

# The mark survives a restart of the Finder
Finder::save_data();
%Finder::sendhash = ();
Finder::restore_data();
is( entry('old')->{p}, '1', 'restart: topic restored' );
is( entry('old')->{u}, 1, 'restart: still unknown' );

# The devices publish again
later(100);
live( 'old',     '1' );
live( 'contact', 'open' );
ok( !exists entry('old')->{u}, 'same value live: time known' );
is( entry('old')->{t}, $Finder::now, 'same value live: new time' );
ok( !exists entry('contact')->{u}, 'live after a change: time known' );
Finder::save_data();
%Finder::sendhash = ();
Finder::restore_data();
is( entry('old')->{p}, '1', 'second restart: topic restored' );
ok( !exists entry('old')->{u}, 'second restart: not marked' );

done_testing();
