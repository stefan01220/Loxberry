#!/usr/bin/env perl
# miniserver.cgi and mqtt.cgi: fetching the location from the Miniserver and the
# credentials for the forms. Umlauts have to survive, and general.json has to stay
# valid UTF-8.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw( tempdir );
use File::Path qw( make_path );
use IO::Socket::IP;
use JSON;
use URI::Escape;

my $repo = "$FindBin::Bin/../../..";
my $home = tempdir( CLEANUP => 1 );
$ENV{LBHOMEDIR} = $home;
make_path( "$home/config/system", "$home/log/system_tmpfs", "$home/bin" );
symlink( "$repo/templates", "$home/templates" ) or die "symlink: $!";
my $generaljson = "$home/config/system/general.json";
my $requestlog  = "$home/requests";

# The SecurePIN check calls sudo - every PIN is right here
open( my $sfh, '>', "$home/bin/sudo" ) or die $!;
print $sfh "#!/bin/sh\nexit 0\n";
close($sfh);
chmod 0755, "$home/bin/sudo";
$ENV{PATH} = "$home/bin:$ENV{PATH}";

my @pids;
# Answers every request with $answer->($path) and logs "$name $path"
sub start_server
{
	my ( $name, $addr, $answer ) = @_;
	my $server = IO::Socket::IP->new( Listen => 10, LocalHost => $addr, LocalPort => 0, ReuseAddr => 1 ) or return;
	my $pid = fork() // die "fork: $!";
	if ($pid) {
		push @pids, $pid;
		return $server->sockport;
	}
	while ( my $client = $server->accept ) {
		my $path = '';
		if ( $name eq 'tls' ) {
			sysread( $client, my $first, 1 );
			$path = defined $first && $first eq "\x16" ? 'handshake' : 'plain';
		}
		else {
			while ( defined( my $line = <$client> ) ) {
				$path = $1 if ( $line =~ /^GET (\S+)/ );
				last if ( $line =~ /^\r?\n$/ );
			}
		}
		open( my $fh, '>>', $requestlog );
		print $fh "$name $path\n";
		close($fh);
		if ( $name ne 'tls' ) {
			my $body = $answer->($path);
			print $client "HTTP/1.1 200 OK\r\nContent-Length: " . length($body) . "\r\nConnection: close\r\n\r\n$body";
		}
		close($client);
	}
	exit 0;
}
END { local $?; kill 'TERM', @pids if @pids; }

# This file is ASCII: K\x{e4}rnten in Latin-1 range, \x{141}\x{f3}d\x{17a} above it
my %location = ( plain => 'Vienna', umlaut => "K\x{e4}rnten", wide => "\x{141}\x{f3}d\x{17a}" );
my $place = "$home/place";

sub loxapp
{
	open( my $fh, '<', $place ) or die $!;
	my $which = <$fh>;
	close($fh);
	return encode_json( { msInfo => { location => $location{$which}, latitude => 46.6, longitude => 13.8 } } );
}

sub set_place { open( my $fh, '>', $place ) or die $!; print $fh $_[0]; close($fh); }

my $name = "B\x{fc}ro";
my $pass = "gr\x{fc}n&1";
my $raw  = $pass;
utf8::encode($raw);

sub write_general
{
	my ($clouddns) = @_;
	open( my $fh, '>', $generaljson ) or die $!;
	print $fh JSON->new->utf8->pretty->canonical->encode( {
		Base => { Lang => 'en', Version => '4.0.1.7', Clouddnsuri => $clouddns // '127.0.0.1:1' },
		Miniserver => { 1 => { Name => $name, Ipaddress => '127.0.0.1', Port => '80',
			Admin => 'admin', Pass => uri_escape($raw) } },
		Mqtt => { Brokeruser => 'loxberry', Brokerpass => $pass },
	} );
	close($fh);
}

# Returns the answer as the browser reads it, and the requests
sub post
{
	my ( $page, %form ) = @_;
	unlink $requestlog;
	my $query = join( '&', map { "$_=" . uri_escape( $form{$_} ) } sort keys %form );
	local $ENV{REQUEST_METHOD} = 'GET';
	local $ENV{QUERY_STRING}   = $query;
	local $ENV{REQUEST_URI}    = "/admin/system/$page";
	my $out = qx("$^X" -I "$repo/libs/perllib" "$repo/webfrontend/htmlauth/system/$page" 2>"$home/stderr");
	my ( $head, $body ) = split( /\r?\n\r?\n/, $out, 2 );
	my ($type) = $head =~ /^Content-Type:\s*(.*?)\r?$/mi;
	# As a browser does: charset of the header, without one UTF-8
	my $latin1 = ( $type // '' ) =~ /charset=iso-8859-1/i;
	my $data = eval { $latin1 ? from_json($body) : from_json( do { my $b = $body; utf8::decode($b); $b } ) };
	my @requests;
	if ( open( my $fh, '<', $requestlog ) ) { chomp( @requests = <$fh> ); }
	diag("Content-Type: " . ( $type // 'none' )) if $ENV{SHOW_TYPE};
	return ( $data, @requests );
}

sub general
{
	open( my $fh, '<:raw', $generaljson ) or die $!;
	local $/;
	# Strict like json_decode in PHP and json.load in Python
	my $content = <$fh>;
	return eval { utf8::decode($content) or die "no UTF-8"; from_json($content) };
}

my $port = start_server( 'ms', '127.0.0.1', \&loxapp ) or die "listen: $!";
my %ms = ( action => 'fetchgeo', msno => 1, ip => '127.0.0.1', port => $port, user => 'admin', pass => 'x',
	preferhttps => 0, porthttps => 443, useclouddns => 0, clouddns => '' );

foreach my $which (qw( plain umlaut wide )) {
	write_general();
	set_place($which);
	my ( $data, @requests ) = post( 'miniserver.cgi', %ms );
	is( $data->{success}, 1, "$which: success" );
	is( $data->{location}, $location{$which}, "$which: the page gets the location" );
	my $general = general();
	ok( $general, "$which: general.json is valid UTF-8" );
	is( $general->{Miniserver}{1}{Location}, $location{$which}, "$which: location in general.json" );
	is( $general->{Miniserver}{1}{Name}, $name, "$which: name of the Miniserver unchanged" );
}
set_place('plain');

SKIP: {
	my $port6 = start_server( 'ms6', '::1', \&loxapp ) or skip( 'no IPv6 here', 1 );
	write_general();
	my ( $data, @requests ) = post( 'miniserver.cgi', %ms, ip => '::1', port => $port6 );
	is( $data->{success}, 1, 'IPv6 address: success' );
}

# Cloud DNS answers with address and port, for HTTP and for HTTPS
my $portssl = start_server( 'tls', '127.0.0.1' ) or die "listen: $!";
my $portdns = start_server( 'dns', '127.0.0.1', sub {
	return encode_json( { IP => "127.0.0.1:$port", IPHTTPS => "127.0.0.1:$portssl" } );
} ) or die "listen: $!";
write_general("127.0.0.1:$portdns");
{
	my ( $data, @requests ) = post( 'miniserver.cgi', %ms, ip => '', port => 80, useclouddns => 1, clouddns => '504F94000000' );
	is( $data->{success}, 1, 'Cloud DNS, HTTP: success' );
}
SKIP: {
	skip( 'no HTTPS in LWP', 1 ) if ( !eval { require LWP::Protocol::https; 1 } );
	my ( $data, @requests ) = post( 'miniserver.cgi', %ms, ip => '', port => 80, preferhttps => 1, useclouddns => 1, clouddns => '504F94000000' );
	is( $requests[1], 'tls handshake', 'Cloud DNS, HTTPS: connects to the HTTPS port' );
}

SKIP: {
	my $port6 = start_server( 'ms6', '::1', \&loxapp ) or skip( 'no IPv6 here', 1 );
	my $dns6 = start_server( 'dns', '127.0.0.1', sub { return encode_json( { IP => "[::1]:$port6" } ) } );
	write_general("127.0.0.1:$dns6");
	my ( $data, @requests ) = post( 'miniserver.cgi', %ms, ip => '', port => 80, useclouddns => 1, clouddns => '504F94000000' );
	is( $data->{success}, 1, 'Cloud DNS, IPv6: success' );
}

write_general();
{
	my ($data) = post( 'miniserver.cgi', action => 'getcredentials', secpin => '1234' );
	is( $data->{miniservers}{1}{user}, 'admin', 'credentials: user' );
	is( $data->{miniservers}{1}{pass}, $pass,   'credentials: password with umlaut' );

	($data) = post( 'mqtt.cgi', action => 'getcfg', secpin => '1234' );
	is( $data->{Mqtt}{Brokerpass}, $pass, 'MQTT broker: password with umlaut' );
}

done_testing();
