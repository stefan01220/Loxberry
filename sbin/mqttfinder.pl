#!/usr/bin/perl
use utf8;
use Time::HiRes;
use LoxBerry::IO;
use LoxBerry::Log;
use LoxBerry::JSON;
use JSON;
use IO::Socket::UNIX;
use warnings;
use strict;

use Net::MQTT::Simple;
# use Hash::Flatten;
use File::Monitor;
use Encode qw(decode encode);
use Scalar::Util qw(refaddr);

# use Data::Dumper;

$SIG{INT} = sub { 
	LOGTITLE "MQTT Finder interrupted by Ctrl-C"; 
	LOGEND; 
	exit 1;
};

$SIG{TERM} = sub { 
	LOGTITLE "MQTT Finder requested to stop"; 
	LOGEND;
	exit 1;	
};

my $datafile = "/dev/shm/mqttfinder.json";
my $cfgfile = "$lbsconfigdir/general.json";
my $unixsocketpath = "/dev/shm/mqttfinder.sock";
my $json;
my $cfg; 

my %sendhash;

my $nextconfigpoll = 0;
my $nextsavedatafile = 0;
my $nextdatacleanup = 0;
my $mqtt;
my $mqtt_tls = 0;

my $pollms = 50;
my $datacleanup_olderthan_secs = 7*24*60*60;
my $retained_valid_secs = 8*24*60*60;       # r counts this long (weekly verify renews it, +1 day margin)
my $datacleanup_interval_secs = 60*60;

# Debug
# my $datacleanup_olderthan_secs = 30;
# my $datacleanup_interval_secs = 10;

my $mqtt_data_received = 0;

# The finder shows what the broker holds (retained) plus what is published live.
# Per topic: p = last payload, t = last live publish or value change,
# r = time the broker last confirmed a retained message (0/undef = not retained),
# u = 1 if the value is only known as retained: it was published at an unknown time
# before t (missing as soon as a live publish was seen).
# It never writes to the broker.
my $replay_quiet_secs = 5;                  # retained replay is over after this much silence
my $verify_interval_secs = 7*24*60*60;      # re-read the broker's retained store this often
my $nextverify = time + $verify_interval_secs;
my %replayseen;                             # topics delivered as retained in the current replay
my $replay_pending = 0;
my $replay_last = 0;
my $conn_id = '';
my $brokerid = '';
my $restored_broker;

my $log = LoxBerry::Log->new (
    package => 'MQTT',
	name => 'MQTT Finder',
	filename => "$lbstmpfslogdir/mqttfinder.log",
	append => 1,
	stdout => 1,
	loglevel => 7,
	addtime => 1
);

LOGSTART "MQTT Finder started";

# Create monitor to handle config file changes
my $monitor = File::Monitor->new();
# Watch only once: watch() on a watched file starts over, so scan() would never
# report a change
$monitor->watch( $cfgfile );

# Open Unix socket
my $unixsock = open_unix_socket( $unixsocketpath );

restore_data();
read_config();
	
# Capture messages
while(1) {
	
	# Check mqtt connection and read config
	if(time>$nextconfigpoll) {
		if(!$mqtt->{socket}) {
			my $tlserror = $mqtt_tls && $IO::Socket::SSL::SSL_ERROR ? " TLS error: $IO::Socket::SSL::SSL_ERROR." : "";
			LOGWARN "No connection to MQTT Server $cfg->{Mqtt}->{Brokerhost} - Check host/port/user/pass and your connection.$tlserror";
		} 
		# LOGINF("Read_config");
		read_config();
		if(time>$nextdatacleanup) {
			data_cleanup();
		}
	}

	# Query MQTT socket
	eval {
		$mqtt->tick();
	};
	check_connection();
	replay_sweep();
	if( time>$nextverify ) {
		verify_retained();
	}
	
	# If no data where received, sleep some time
	if( $mqtt_data_received == 0 ) {
		Time::HiRes::sleep( $pollms/1000 );
	} else {
		$mqtt_data_received = 0;
	}
	
	if( time>$nextsavedatafile ) {
		save_data();
		
		if( my $connection = $unixsock->accept ) {
			my $line = <$connection>;
			chomp($line);
			LOGDEB "Unixsock: $line";
			process_unixsock($line);
		}
		
		
		$nextsavedatafile = Time::HiRes::time()+1;
	}
	
	
}

sub received
{

	my ($topic, $message, $retain) = @_;

	# A (re)connect of Net::MQTT::Simple resubscribes by itself: the broker
	# then replays its retained store before any live message arrives.
	check_connection();

	utf8::encode($topic);
	# LoxBerry::JSON writes UTF-8 bytes, so topic and payload must both be bytes.
	# A decoded payload makes Perl write the whole file as Latin-1 or double
	# encoded UTF-8, depending on the other payloads (#1576).
	# Net::MQTT::Simple delivers the payload as raw bytes: keep valid UTF-8,
	# convert anything else from Latin-1. decode() with FB_CROAK consumes its
	# argument, so it gets a copy.
	if (utf8::is_utf8($message)) {
		utf8::encode($message);
	} else {
		my $copy = $message;
		if (!eval { decode('UTF-8', $copy, Encode::FB_CROAK); 1 }) {
			$message = encode('UTF-8', decode('latin1', $message));
		}
	}
	LOGOK "MQTT received: $topic: $message" . ( $retain ? " (retained)" : "" );

	# Remember that we have currently have received data
	$mqtt_data_received = 1;

	my $now = Time::HiRes::time();

	# An empty payload means the retained message was deleted on the broker
	# (or there is no value at all): the topic leaves the finder as well.
	if( $message eq '' ) {
		delete $sendhash{$topic};
		return;
	}

	if( $retain ) {
		# Replay of the broker's retained store: proves that the broker holds
		# the topic, but not that anybody still publishes it. Only a changed
		# value counts as news and renews t.
		$replay_last = $now;
		$replayseen{$topic} = 1;
		if( !defined $sendhash{$topic}{p} or $sendhash{$topic}{p} ne $message ) {
			$sendhash{$topic}{t} = $now;
			$sendhash{$topic}{u} = 1;
		}
		$sendhash{$topic}{p} = $message;
		$sendhash{$topic}{r} = $now;
		return;
	}

	# Live publish
	$sendhash{$topic}{p} = $message;
	$sendhash{$topic}{t} = $now;
	delete $sendhash{$topic}{u};
	
}

sub read_config
{
	my $configs_changed = 0;
	$nextconfigpoll = time+5;
	
	
	my @changes = $monitor->scan;
	
	
	if(!defined $cfg or @changes) {
		$configs_changed = 1;
	}

	# Reconnect if MQTT connection is dead, even without config change
	if($mqtt and !$mqtt->{socket}) {
		LOGWARN "MQTT connection lost — forcing reconnect";
		$configs_changed = 1;
	}

	if($configs_changed == 0) {
		return;
	}
	
	LOGOK "Reading config";

	# Remember old broker to detect changes
	my $old_brokerhost = defined $cfg ? ($cfg->{Mqtt}->{Brokerhost} // '') : undef;
	my $old_brokerport = defined $cfg ? ($cfg->{Mqtt}->{Brokerport} // '') : undef;

	# General.json Config file
	$json = LoxBerry::JSON->new();
	my $newcfg = eval { $json->open(filename => $cfgfile, readonly => 1) };

	if(!$newcfg or !$newcfg->{Mqtt}) {
		LOGCRIT "Could not read json configuration. Possibly not a valid json?";
		return;
	}
	$cfg = $newcfg;

	$brokerid = ($cfg->{Mqtt}->{Brokerhost} // '') . ":" . ($cfg->{Mqtt}->{Brokerport} // '');

	# A cache restored at startup belongs to the broker it was written for
	if( defined $restored_broker ) {
		if( $restored_broker ne $brokerid ) {
			LOGOK "Restored topic cache is from broker $restored_broker, not $brokerid — clearing topic cache";
			%sendhash = ();
		}
		undef $restored_broker;
	}

	# Clear topic cache when broker connection changes
	if( defined $old_brokerhost &&
	    ( ($cfg->{Mqtt}->{Brokerhost} // '') ne $old_brokerhost ||
	      ($cfg->{Mqtt}->{Brokerport} // '') ne $old_brokerport ) ) {
		LOGOK "Broker changed ($old_brokerhost:$old_brokerport -> " .
		      $cfg->{Mqtt}->{Brokerhost} . ":" . $cfg->{Mqtt}->{Brokerport} .
		      ") — clearing topic cache";
		%sendhash = ();
	}

	# Checking, if mqttfinder is disabled
	if( defined $cfg->{Mqtt}->{Finderdisabled} and is_enabled( $cfg->{Mqtt}->{Finderdisabled} ) ) {
		LOGOK "LoxBerry MQTT Finder is disabled in general.json. Exiting...";
		unlink $datafile;
		exit(0);
	}

	# Checking broker settings
	if( !defined $cfg->{Mqtt}->{Brokerhost} and !defined $cfg->{Mqtt}->{Brokerport} ) { 
		LOGCRIT "general.json: Brokerhost or Brokerport not defined. MQTT Gateway too old?";
		return;
	}
	if(! defined $pollms ) {
		$pollms = 50; 
	}
	
	# Unsubscribe old topics
	if($mqtt) {
		eval {
			LOGINF "UNsubscribing #";
			$mqtt->unsubscribe('#');
		};
		if ($@) {
			LOGERR "Exception catched on unsubscribing old topics: $!";
		}
	}
	
	undef $mqtt;
	# LoxBerry::IO keeps its own reference and would return the old connection
	undef $LoxBerry::IO::mqtt;
	
	# An external broker may require TLS. Let LoxBerry::IO decide that and connect,
	# so its TLS and certificate settings apply. The local broker is used on the
	# plain port as before.
	$mqtt_tls = 0;
	my $tlsinfo = "";
	if( !is_enabled( $cfg->{Mqtt}->{Uselocalbroker} // 'true' ) ) {
		# LoxBerry::System reads general.json only once per process - hand it the
		# current settings, otherwise a changed setting would go unnoticed
		LoxBerry::System::read_generaljson();
		$LoxBerry::System::mqttcfg = $cfg->{Mqtt};
		my $cred = LoxBerry::IO::mqtt_connectiondetails();
		if( $cred->{tls} ) {
			$mqtt_tls = 1;
			$tlsinfo = " with TLS, certificate validation " . ($cred->{tls_verify} ? "on" : "off");
			$IO::Socket::SSL::SSL_ERROR = undef;
		}
	}
	
	# Reconnect MQTT broker
	LOGINF "Connecting MQTT Server " . $cfg->{Mqtt}->{Brokerhost} . ":" . $cfg->{Mqtt}->{Brokerport} . $tlsinfo;
	eval {
		
		$ENV{MQTT_SIMPLE_ALLOW_INSECURE_LOGIN} = 1;
		
		if($cfg->{Mqtt}->{Brokeruser} or $cfg->{Mqtt}->{Brokerpass}) {
			LOGINF "Login at MQTT Server with user $cfg->{Mqtt}->{Brokeruser}";
		}
		
		if($mqtt_tls) {
			# Includes the login
			$mqtt = LoxBerry::IO::mqtt_connect() or die "LoxBerry::IO::mqtt_connect failed\n";
		} else {
			$mqtt = Net::MQTT::Simple->new($cfg->{Mqtt}->{Brokerhost}.":".$cfg->{Mqtt}->{Brokerport});
			if($cfg->{Mqtt}->{Brokeruser} or $cfg->{Mqtt}->{Brokerpass}) {
				$mqtt->login($cfg->{Mqtt}->{Brokeruser}, $cfg->{Mqtt}->{Brokerpass});
			}
		}
		
		LOGINF "Subscribing #";
		$mqtt->subscribe('#', \&received);
	};
	if ($@) {
		LOGERR "Exception catched on reconnecting and subscribing: $@";
	}
	
}


sub restore_data
{
	# Keep the topic cache over a finder restart (tmpfs: only a reboot clears it).
	# Only files written by this version (with "broker") are taken over.
	# Topics and payloads are UTF-8 bytes (see received()), so the file is read
	# raw and decoded as bytes, the same way save_data() writes it.
	return if !-e $datafile;
	my $data = eval {
		open( my $fh, '<:raw', $datafile ) or die "open: $!\n";
		local $/;
		my $raw = <$fh>;
		close $fh;
		JSON->new->decode($raw);
	};
	if( $@ or ref $data ne 'HASH' ) {
		LOGWARN "Could not restore topic cache from $datafile: " . ( $@ || 'no JSON object' );
		return;
	}
	if( !defined $data->{broker} or ref $data->{incoming} ne 'HASH' ) {
		LOGINF "Topic cache in $datafile has an old format - not restored";
		return;
	}
	foreach my $topic ( keys %{ $data->{incoming} } ) {
		my $e = $data->{incoming}->{$topic};
		next if ref $e ne 'HASH' or !defined $e->{p};
		$sendhash{$topic} = { p => $e->{p}, t => $e->{t} // 0, r => $e->{r} // 0 };
		$sendhash{$topic}{u} = 1 if $e->{u};
	}
	$restored_broker = $data->{broker};
	LOGOK "Restored " . scalar(keys %sendhash) . " topics from $datafile";
}

sub check_connection
{
	# Every new connection (or resubscribe) starts with a replay of all retained messages
	my $id = ( $mqtt and $mqtt->{socket} ) ? refaddr( $mqtt->{socket} ) . ':' . ( $mqtt->{last_connect} // 0 ) : '';
	if( $id ne '' and $id ne $conn_id ) {
		start_replay();
	}
	$conn_id = $id;
}

sub start_replay
{
	%replayseen = ();
	$replay_pending = 1;
	$replay_last = Time::HiRes::time();
}

sub replay_sweep
{
	# After the replay: a topic we had as retained that the broker did not deliver
	# any more was deleted (or expired) there while we were not looking.
	return if !$replay_pending;
	return if !$mqtt or !$mqtt->{socket};
	return if Time::HiRes::time() < $replay_last + $replay_quiet_secs;
	# No retained message at all: not a proof of anything (subscription lost or
	# not working, ACL, ...) - never empty the catalog on that.
	return if !%replayseen;
	$replay_pending = 0;
	my $removed = 0;
	foreach my $topic ( keys %sendhash ) {
		my $e = $sendhash{$topic};
		next if !$e->{r} or $replayseen{$topic};
		if( ( $e->{t} // 0 ) > $e->{r} ) {
			# still published live since: keep it, normal 7-day rule
			$e->{r} = 0;
		} else {
			delete $sendhash{$topic};
			$removed++;
		}
	}
	%replayseen = ();
	LOGOK "Retained replay finished: $removed topics no longer on the broker removed, " . scalar(keys %sendhash) . " topics";
}

sub verify_retained
{
	# Resubscribe once in a while to read the broker's retained store again
	# (picks up messages that expired on the broker without a delete message).
	$nextverify = time + $verify_interval_secs;
	return if !$mqtt or !$mqtt->{socket};
	LOGINF "Verifying retained topics: resubscribing #";
	eval {
		$mqtt->unsubscribe('#');
		start_replay();
		$mqtt->subscribe('#', \&received);
	};
	if ($@) {
		LOGERR "Exception catched on resubscribing: $@";
	}
}


sub save_data
{
	# Relayed topics are saved on RAMDISK for the UI, the watchdog and plugins.
	# Write a temporary file and rename it, so readers always find a complete
	# file - deleting and recreating it every second left moments without it
	# (#1593). Topics and payloads are UTF-8 bytes (see received()), so the JSON
	# text is written as it is, like LoxBerry::JSON->write() did.
	my $json = eval { JSON->new->pretty->canonical(1)->encode( { broker => $brokerid, incoming => \%sendhash } ) };
	if ( $@ or !defined $json ) {
		LOGERR "Could not encode topic data: $@";
		return;
	}
	my $tmpfile = "$datafile.tmp";
	if ( open( my $fh, '>', $tmpfile ) ) {
		print $fh $json;
		close $fh;
		rename( $tmpfile, $datafile ) or LOGERR "Could not rename $tmpfile to $datafile: $!";
	} else {
		LOGERR "Could not write $tmpfile: $!";
	}
}

sub data_cleanup
{
	LOGOK "data_cleanup started: " . scalar(keys %sendhash) . " topics";
	my $deltime = time - $datacleanup_olderthan_secs;
	my $retainedtime = time - $retained_valid_secs;
	foreach( keys %sendhash ) {
		# Topics the broker still holds as retained stay: the finder mirrors the broker.
		# r only counts while it is fresh (every replay renews it); an old r is treated
		# like no r, so topics of an empty broker do not stay forever.
		my $r = $sendhash{$_}->{r};
		if( ( !$r or $r < $retainedtime ) and ( $sendhash{$_}->{t} // 0 ) < $deltime ) {
			delete $sendhash{$_};
		}
	}
	$nextdatacleanup = time + $datacleanup_interval_secs;
	LOGOK "data_cleanup finished: " . scalar(keys %sendhash) . " topics";
	
}



sub open_unix_socket {
	my $path = shift;
	
	unlink $path if -e $path;
	
	my $socket = IO::Socket::UNIX->new(
		Type => SOCK_STREAM(),
		Local => $path,
		Listen => 1,
	);
	$socket->blocking(0);
	return $socket;
	
}

sub process_unixsock {
	my $line = shift;
	
	
}

END
{
	if($mqtt) {
		$mqtt->disconnect()
	}
	
	if($log) {
		LOGEND "MQTT Finder exited";
	}
}

