#!/usr/bin/env perl
# sbin/mqtt-handler.pl: Mosquitto config for all port settings, and when Mosquitto is restarted
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs sbin stubs etc/mosquitto/conf.d etc/mosquitto/tls etc/systemd) );

sub spew { my ( $f, $c, $mode ) = @_; open( my $fh, '>', $f ) or die "$f: $!"; print $fh $c; close $fh; chmod $mode, $f if $mode; }
sub slurp { my ($f) = @_; open( my $fh, '<', $f ) or return ''; local $/; return <$fh> // ''; }

# A copy that only knows the folders of this test. All commands that would
# change the computer are replaced by scripts that write down the call.
my $script = slurp("$repo/sbin/mqtt-handler.pl");
$script =~ s{(["\s])/etc/(mosquitto|systemd)}{$1$home/etc/$2}g;
$script =~ s{if \( \$> != 0 \)}{if (0)};
unlike( $script, qr{["\s]/etc/(?:mosquitto|systemd)|\$> != 0}, 'no path to the real configuration' ) or BAIL_OUT('mqtt-handler.pl changed');
spew( "$home/sbin/mqtt-handler.pl", $script );
spew( "$home/stubs/$_", "#!/bin/sh\necho \"$_ \$*\" >> $home/calls\n", 0755 ) for qw(pkill pgrep chown mosquitto_passwd su sudo);
# The file "down" stands for a Mosquitto that does not start
spew( "$home/stubs/systemctl", "#!/bin/sh\necho \"systemctl \$*\" >> $home/calls\n[ \"\$1\" != is-active ] || [ ! -e $home/down ]\n", 0755 );
spew( "$home/sbin/mqtt-cert-handler.sh", <<"SH", 0755 );
#!/bin/sh
cd $home/etc/mosquitto/tls
case \$1 in create) for f in ca.crt server.crt server.key; do echo x > \$f; done;; revoke) rm -f *;; esac
echo '{"success":true}'
SH
spew( "$home/config/system/mqttgateway.json", '{}' );

my $conf = "$home/config/system/mosquitto/mosq_mqttgateway.conf";
my $out;

sub run {
	my ( $action, %mqtt ) = @_;
	spew( "$home/config/system/general.json",
		encode_json( { Base => {}, Mqtt => { Uselocalbroker => 'true', Brokeruser => 'u', Brokerpass => 'p', Brokerport => 1883, Websocketport => 9001, Tlsenabled => 'false', %mqtt } } ) );
	unlink "$home/calls";
	local $ENV{LBHOMEDIR} = $home;
	local $ENV{PATH} = "$home/stubs:$ENV{PATH}";
	$out = `'$^X' '-I$repo/libs/perllib' '$home/sbin/mqtt-handler.pl' 'action=$action' 2>$home/stderr`;
	is( $?, 0, "$action: runs" ) or diag( slurp("$home/stderr") );
	return join ' ', slurp($conf) =~ /^listener(.*)$/mg;
}
sub restarted { return slurp("$home/calls") =~ /^systemctl restart mosquitto$/m ? 1 : 0 }

# Every line "listener" has a valid port, and no port is there twice
my @cases = (
	[ 'default',                          {},                                         '1883 9001' ],
	[ 'ports as text',                    { Brokerport => '1884', Websocketport => '9002' }, '1884 9002' ],
	[ 'websocket port empty',             { Websocketport => '' },                    '1883 9001' ],
	[ 'websocket port missing',           { Websocketport => undef },                 '1883 9001' ],
	[ 'websocket port too large',         { Websocketport => 70000 },                 '1883 9001' ],
	[ 'websocket port 0',                 { Websocketport => 0 },                     '1883 9001' ],
	[ 'broker port empty',                { Brokerport => '' },                       '1883 9001' ],
	[ 'websocket port = broker port',     { Websocketport => 1883 },                  '1883' ],
	[ 'port with a leading zero',         { Websocketport => '01883' },               '1883' ],
	[ 'broker port = default websocket',  { Brokerport => 9001, Websocketport => '' }, '9001' ],
	[ 'TLS off: its port does not count', { Tlsport => 1883 },                        '1883 9001' ],
);
is( run( 'mosquitto_set', %{ $_->[1] } ), " " . join( '  ', split ' ', $_->[2] ), $_->[0] ) for @cases;
like( slurp("$home/stderr") . slurp($conf), qr/protocol websockets/, 'websockets protocol is there with its listener' );

run( 'mosquitto_set', Websocketport => 1883 );
unlike( slurp($conf), qr/protocol websockets/, 'websockets listener left out: broker port stays plain MQTT' );
like( slurp("$home/stderr") . slurp("$home/log/system_tmpfs/mqtt-handler.log"), qr/Websocketport 1883 is already used as Brokerport/, 'and it is in the log' );

# Restart only if needed: a reload does not open or close ports
run('mosquitto_set');
ok( restarted(), 'port changed: restart' );
run('mosquitto_set');
ok( !restarted(), 'nothing changed: no restart' );
like( slurp("$home/calls"), qr/^pkill -HUP mosquitto$/m, 'but a reload, for the users' );
run( 'mosquitto_set', Brokerpass => 'other' );
ok( !restarted(), 'only the password changed: no restart' );

# The page shows an error if Mosquitto does not run with the new settings
run('mosquitto_set');
is( $out, "{\"success\":true}\n", 'Mosquitto runs: success' );
spew( "$home/down", '' );
run( 'mosquitto_set', Websocketport => 80 );
is( $out, "{\"success\":false}\n", 'Mosquitto does not start: no success' );
like( slurp("$home/stderr") . slurp("$home/log/system_tmpfs/mqtt-handler.log"), qr/Mosquitto is not running/, 'and it is in the log' );
run( 'mosquitto_set', Uselocalbroker => 'false' );
is( $out, "{\"success\":true}\n", 'external broker: the local Mosquitto does not count' );
unlink "$home/down";
run('mosquitto_set');

# Certificates
my %tls = ( Tlsenabled => 'true', Tlsport => 8883 );
is( run( 'mosquitto_set', %tls ), ' 1883  9001', 'TLS on without certificate: no TLS listener' );
is( run( 'mqtt_create_cert', %tls ), ' 1883  8883  9001', 'certificate created: TLS listener is there' );
ok( restarted(), 'and Mosquitto is restarted' );
is( $out, "{\"success\":true}\n", 'the page gets only the answer of the certificate script' );
is( run( 'mosquitto_set', %tls, Tlsport => 1883 ), ' 1883  9001', 'TLS port = broker port: no TLS listener' );
unlike( slurp($conf), qr/certfile/, 'and no certificate for the broker port' );
is( run( 'mosquitto_set', %tls, Websocketport => 8883 ), ' 1883  8883', 'websocket port = TLS port: no websockets listener' );
is( run( 'mosquitto_set', %tls ), ' 1883  8883  9001', 'all three listeners' );
is( run( 'mqtt_revoke_cert', %tls ), ' 1883  9001', 'certificate deleted: TLS listener is gone' );
ok( restarted(), 'and Mosquitto is restarted' );
run( 'mqtt_create_cert', Tlsenabled => 'false' );
unlike( slurp("$home/calls"), qr/^(?:systemctl|pkill)/m, 'certificate created with TLS off: Mosquitto is left alone' );
run( 'mqtt_create_cert', %tls, Uselocalbroker => 'false' );
unlike( slurp("$home/calls"), qr/^(?:systemctl|pkill)/m, 'certificate created with an external broker: Mosquitto is left alone' );

done_testing();
