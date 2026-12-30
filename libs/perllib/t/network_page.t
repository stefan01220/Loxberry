#!/usr/bin/env perl
# Network settings (network.cgi): form values, interface names and checks
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use HTML::Entities qw(decode_entities);
use URI::Escape qw(uri_escape);

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs templates webfrontend/htmlauth/system bin) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
symlink( "$repo/templates/system", "$home/templates/system" ) or die "templates/system: $!";
put( 'data/system/plugindatabase.json', '{"plugins":{}}' );

# The page runs against files and commands of this test, never against the
# network settings of this computer
my $cgi = slurp("$repo/webfrontend/htmlauth/system/network.cgi");
my $n = 0;
$n++ while $cgi =~ s{'/etc/network/interfaces'}{'$home/interfaces'};
$n++ while $cgi =~ s{/sbin/ifup --no-act}{$home/bin/ifup --no-act};
$n++ while $cgi =~ s{/tmp/lb_network_interfaces_test}{$home/interfaces_test};
is( $n, 3, 'all paths of the page point to the test folder' ) or BAIL_OUT('paths in network.cgi changed');
put( 'webfrontend/htmlauth/system/network.cgi', $cgi );
command( 'ifup', 'exit 0' );
command( 'sudo', qq{case "\$1" in *network-interfaces-write.pl) cat > "$home/interfaces" ;; esac} );
command( 'iwconfig', q(echo 'lo        no wireless extensions.'; echo 'wlan0     IEEE 802.11  ESSID:"x"'; echo '          Mode:Managed') );
command( 'ip', q(cat <<'X'
1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536 qdisc noqueue state UNKNOWN mode DEFAULT group default qlen 1000
    link/loopback 00:00:00:00:00:00 brd 00:00:00:00:00:00
2: eth0@if5: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP mode DEFAULT group default qlen 1000
    link/ether 02:00:00:00:00:01 brd ff:ff:ff:ff:ff:ff link-netnsid 0
3: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP mode DEFAULT group default qlen 1000
    link/ether 02:00:00:00:00:02 brd ff:ff:ff:ff:ff:ff
4: eth0.10@eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP mode DEFAULT group default qlen 1000
    link/ether 02:00:00:00:00:01 brd ff:ff:ff:ff:ff:ff
X
) );

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

sub command {
	my ( $name, $code ) = @_;
	put( "bin/$name", "#!/bin/sh\n$code\n" );
	chmod( 0755, "$home/bin/$name" );
}

sub slurp {
	my ($file) = @_;
	open( my $fh, '<', $file ) or die "$file: $!";
	local $/;
	return scalar <$fh>;
}

# Opens the page, or saves the form with the given fields
sub page {
	my %fields = @_;
	local $ENV{LBHOMEDIR}         = $home;
	local $ENV{PATH}              = "$home/bin:$ENV{PATH}";
	local $ENV{GATEWAY_INTERFACE} = 'CGI/1.1';
	local $ENV{REQUEST_METHOD}    = 'GET';
	local $ENV{REQUEST_URI}       = '/admin/system/network.cgi';
	local $ENV{QUERY_STRING}      = join( '&', map { "$_=" . uri_escape( $fields{$_} ) } sort keys %fields );
	my $out = qx("$^X" "-I$repo/libs/perllib" "$home/webfrontend/htmlauth/system/network.cgi" 2>"$home/stderr");
	is( $?, 0, 'page runs' ) or diag( slurp("$home/stderr") );
	return $out;
}

# Value of an input field as the browser reads it
sub value {
	my ( $html, $id ) = @_;
	return $html =~ /<input[^>]*? value="([^"]*)" id='\Q$id\E'/ ? decode_entities($1) : undef;
}

my %wifi = ( saveformdata => 1, netzwerkanschluss => 'wlan0', netzwerkadressen => 'dhcp', netzwerkadressen_IPv6 => 'auto', netzwerkssid => 'Home' );
my %static = (
	saveformdata => 1, netzwerkanschluss => 'eth0', netzwerkadressen => 'manual', netzwerkadressen_IPv6 => 'auto',
	netzwerkipadresse => '192.168.1.10', netzwerkipmaske => '255.255.255.0', netzwerkgateway => '192.168.1.1', netzwerknameserver => '192.168.1.1',
);

# --- Wifi key: what is saved has to come back into the form ---
foreach my $key ( 'plainkey1', 'abcdefgh"xyz', 'a&amp;b&lt;cd', q(it's <my> key), '0123456789abcdef' x 4 ) {
	put( 'interfaces', '' );
	page( %wifi, netzwerkschluessel => $key );
	like( slurp("$home/interfaces"), qr/^\s*wpa-psk \Q$key\E$/m, "key is saved: $key" );
	is( value( page(), 'netzwerkschluessel' ), $key, "key is in the form again: $key" );
}
put( 'interfaces', "auto wlan0\niface wlan0 inet dhcp\n  wpa-ssid Tom \"&amp;\" Co\n  wpa-psk plainkey1\n" );
is( value( page(), 'netzwerkssid' ), 'Tom "&amp;" Co', 'SSID is in the form' );
foreach my $key ( 'short', 'x' x 64, 'a' x 65 ) {
	put( 'interfaces', 'OLD' );
	page( %wifi, netzwerkschluessel => $key );
	is( slurp("$home/interfaces"), 'OLD', 'invalid key is not saved: ' . length($key) . ' characters' );
}

# --- SSID: umlauts and special characters, at most 32 bytes (an umlaut has two) ---
foreach my $ssid ( "M\xc3\xbcller WLAN", q(Tom's Netz & <Co>), "\xc3\xbc" x 16 ) {
	put( 'interfaces', '' );
	page( %wifi, netzwerkschluessel => 'plainkey1', netzwerkssid => $ssid );
	like( slurp("$home/interfaces"), qr/^\s*wpa-ssid \Q$ssid\E$/m, "SSID is saved: $ssid" );
	is( value( page(), 'netzwerkssid' ), $ssid, "SSID is in the form again: $ssid" );
}
put( 'interfaces', 'OLD' );
page( %wifi, netzwerkschluessel => 'plainkey1', netzwerkssid => "\xc3\xbc" x 17 );
is( slurp("$home/interfaces"), 'OLD', 'SSID with 34 bytes is not saved' );

# --- Interface names ---
my $form = page();
ok( $form =~ /<input id="netzwerkanschluss_eth0" [^>]*value="eth0"/, 'eth0@if5 is offered as eth0' );
ok( $form !~ /eth0\@/, 'no name with @' );
page(%static);
like( slurp("$home/interfaces"), qr/^iface eth0 inet static$/m, 'static address is saved' );

put( 'interfaces', "auto eth0.10\niface eth0.10 inet dhcp\n" );
my $vlan = page();
ok( $vlan =~ /<input id="netzwerkanschluss_eth0\.10" [^>]*value="eth0\.10"/, 'eth0.10@eth0 is offered as eth0.10' );
ok( $vlan =~ /this\.value == "eth0\.10"/ && $vlan !~ /\$\('#netzwerkanschluss_/, 'interface with a dot is selected by its value' );

# --- Several name servers ---
my %static6 = ( netzwerkadressen_IPv6 => 'manual', netzwerkipadresse_IPv6 => 'fd00::10', netzwerkipmaske_IPv6 => 64 );
put( 'interfaces', '' );
page( %static, %static6, netzwerknameserver => '192.168.1.1 9.9.9.9', netzwerknameserver_IPv6 => 'fd00::1 2620:fe::fe' );
like( slurp("$home/interfaces"), qr/^\s*dns-nameservers 192\.168\.1\.1 9\.9\.9\.9$/m, 'two IPv4 name servers are saved' );
like( slurp("$home/interfaces"), qr/^\s*dns-nameservers fd00::1 2620:fe::fe$/m, 'two IPv6 name servers are saved' );
my $two = page();
is( value( $two, 'netzwerknameserver' ), '192.168.1.1 9.9.9.9', 'both IPv4 name servers are in the form again' );
is( value( $two, 'netzwerknameserver_IPv6' ), 'fd00::1 2620:fe::fe', 'both IPv6 name servers are in the form again' );

# --- Invalid addresses: message instead of a crash, every message once ---
sub refused {
	my ( $name, $text, %change ) = @_;
	put( 'interfaces', 'OLD' );
	my $html = page( %static, %change );
	my @hits = $html =~ /(\Q$text\E)/g;
	is( scalar(@hits), 1, "$name: message is shown once" );
	is( slurp("$home/interfaces"), 'OLD', "$name: nothing saved" );
	return $html;
}
refused( 'address', 'IPv4: The IP address is invalid.', netzwerkipadresse => '192.168.1' );
refused( 'address with leading zeros', 'IPv4: The IP address is invalid.', netzwerkipadresse => '192.168.001.010' );
refused( 'mask', 'IPv4: The IP netmask is invalid.', netzwerkipmaske => '255.255.255' );
refused( 'mask with a gap', 'IPv4: The IP netmask is invalid.', netzwerkipmaske => '255.0.255.0' );
refused( 'mask the form allows', 'IPv4: The IP netmask is invalid.', netzwerkipmaske => '255.255.255.000' );
refused( 'gateway', 'IPv4: The gateway IP address is invalid.', netzwerkgateway => 'router' );
foreach my $dns ( '', ' ', 'router', '192.168.1.1 router', '192.168.1.1,9.9.9.9' ) {
	refused( "name server '$dns'", 'IPv4: The nameserver address is invalid.', netzwerknameserver => $dns );
}
refused( 'gateway in another subnet', 'IPv4: The gateway IP address is not in your IP subnet', netzwerkgateway => '192.168.2.1' );
my %v6 = ( netzwerkadressen_IPv6 => 'manual', netzwerkipadresse_IPv6 => 'xyz', netzwerkipmaske_IPv6 => 64, netzwerknameserver_IPv6 => 'fd00::1' );
refused( 'IPv6 address', 'IPv6: The IPv6 address is invalid.', %v6 );
refused( 'IPv6 name server', 'IPv6: The nameserver address is invalid.', %static6, netzwerknameserver_IPv6 => 'fd00::1 9.9.9.9' );
refused( 'gateway and IPv6', 'IPv4: The gateway IP address is invalid.', %v6, netzwerkgateway => 'router' );
ok( refused( 'IPv4 and IPv6', 'IPv4: The IP address is invalid.', %v6, netzwerkipadresse => '192.168.1' )
	=~ /IPv4: The IP address is invalid[^\n]*<br>\s*IPv6: The IPv6 address is invalid/, 'IPv4 and IPv6: one message per line' );

done_testing();
