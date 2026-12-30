#!/usr/bin/env perl
# Opening the network page (network.cgi) removes the old network settings from
# general.json, but keeps the name of the LoxBerry
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs templates bin) );
symlink( "$repo/templates/system", "$home/templates/system" ) or die "templates/system: $!";
put( 'data/system/plugindatabase.json', '{"plugins":{}}' );
foreach my $command (qw(ip iwconfig sudo)) {
	put( "bin/$command", "#!/bin/sh\nexit 0\n" );
	chmod( 0755, "$home/bin/$command" );
}

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

sub config {
	open( my $fh, '<', "$home/config/system/general.json" ) or die "general.json: $!";
	local $/;
	return decode_json(<$fh>);
}

# Opens the page with the given Network section, returns the section afterwards
sub open_page {
	my ($network) = @_;
	copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
	my $cfg = config();
	$cfg->{Network} = $network if ($network);
	put( 'config/system/general.json', encode_json($cfg) );
	local $ENV{LBHOMEDIR}         = $home;
	local $ENV{PATH}              = "$home/bin:$ENV{PATH}";
	local $ENV{GATEWAY_INTERFACE} = 'CGI/1.1';
	local $ENV{REQUEST_METHOD}    = 'GET';
	local $ENV{REQUEST_URI}       = '/admin/system/network.cgi';
	local $ENV{QUERY_STRING}      = '';
	my $out = qx("$^X" "-I$repo/libs/perllib" "$repo/webfrontend/htmlauth/system/network.cgi" 2>"$home/stderr");
	ok( $? == 0 && $out =~ /netzwerkanschluss/, 'page is shown' ) or diag( qx(cat "$home/stderr") );
	return config()->{Network};
}

is_deeply( open_page( { Friendlyname => "Haus S\x{fc}d" } ), { Friendlyname => "Haus S\x{fc}d" }, 'name stays' );
is_deeply(
	open_page( { Friendlyname => 'Home', Interface => 'eth0', Ssid => 'x', Ipv4 => { Type => 'dhcp' }, Ipv6 => { Type => 'auto' } } ),
	{ Friendlyname => 'Home' },
	'old settings are removed, name stays'
);
ok( !%{ open_page( { Interface => 'eth0', Wpa => 'secret' } ) // {} }, 'old settings without a name are removed' );
is( open_page(), undef, 'no section: nothing is added' );

done_testing();
