#!/usr/bin/perl
# Runs the shipped MQTT transformer http2mqtt.php against a small local web
# server and checks what the server receives and what the transformer returns.
use strict;
use warnings;
use Test::More;
use File::Basename;
use File::Spec;
use File::Temp qw(tempdir);
use IO::Socket::INET;
use JSON;

my $repo = File::Spec->rel2abs( dirname(__FILE__) . '/../../..' );
my $script = "$repo/bin/mqtt/transform/shipped/udpin/generic/http2mqtt.php";
my $php = $ENV{PHP_BIN} || 'php';
plan skip_all => 'php with curl not found' if ( qx($php -m 2>/dev/null) !~ /^curl$/m );

my $dir = tempdir( CLEANUP => 1 );
my %pages = (
	'/text'   => 'abcdefghij',
	'/long'   => 'x' x 3000,
	'/zero'   => '0',
	'/empty'  => '',
	'/json'   => '{"a": 1, "b": "ü"}',
	'/jsonp'  => 'callback({"a": 1});',
	'/latin1' => "Bew\xF6lkt",
	'/umlaut' => 'x' x 2499 . 'ü',
);

my $server = IO::Socket::INET->new( LocalAddr => '127.0.0.1', Listen => 5, ReuseAddr => 1 ) or die "No server: $!";
my $base = 'http://127.0.0.1:' . $server->sockport();
my $pid = fork() // die $!;
if ( !$pid ) {
	while ( my $c = $server->accept() ) {
		my ($head, $body) = ('', '');
		while ( my $line = <$c> ) { last if ( $line =~ /^\r?\n$/ ); $head .= $line; }
		read( $c, $body, $1 ) if ( $head =~ /^Content-Length:\s*(\d+)/mi );
		my ($method, $path) = split( ' ', $head );
		my ($type) = $head =~ /^Content-Type:\s*(.*?)\r?$/mi;
		open( my $fh, '>', "$dir/req" ) or die $!;
		print $fh encode_json( { method => $method, path => $path, type => $type, body => $body } );
		close $fh;
		my $page = $pages{$path} // 'ok';
		print $c "HTTP/1.1 200 OK\r\nContent-Length: " . length($page) . "\r\nConnection: close\r\n\r\n$page";
		close $c;
	}
	exit;
}
END { if ( $pid ) { my $rc = $?; kill( 'KILL', $pid ); waitpid( $pid, 0 ); $? = $rc; } }

# Returns the output of the transformer and the request the server received
sub call {
	my ($message) = @_;
	unlink "$dir/req";
	my $param = JSON->new->utf8(0)->encode( { 'my/topic' => $message } );
	$param =~ s/'/'\\''/g;
	my $out = qx($php -d display_errors=stderr $script '$param' 2>$dir/stderr);
	my $req = {};
	if ( open( my $fh, '<', "$dir/req" ) ) { local $/; $req = decode_json(<$fh>); }
	return ( eval { decode_json($out) } || {}, $req );
}

# GET
my ($r, $q) = call("$base/text");
is( $r->{'my/topic'}, 'abcdefghij', 'GET: page' );
is( $r->{'my/topic/_httpstatus'}, 200, 'GET: status' );
is( $q->{method}, 'GET', 'GET is the default' );
($r) = call("$base/text start:2 length:3 timeout:2");
is( $r->{'my/topic'}, 'cde', 'start and length' );
($r) = call("$base/text start:20");
ok( !exists $r->{'my/topic'}, 'start behind the end of the page: no value' );
is( $r->{'my/topic/_httpstatus'}, 200, 'start behind the end of the page: status' );
($r) = call("$base/long");
is( length( $r->{'my/topic'} ), 2500, 'default length' );
($r) = call("$base/json length:2");
is( $r->{'my/topic'}, "{\"a\":1,\"b\":\"\x{fc}\"}", 'JSON is not cut' );
($r) = call("$base/jsonp");
is( $r->{'my/topic'}, '{"a":1}', 'JSONP' );

# POST and PUT send exactly the data after the options (examples of the wiki)
(undef, $q) = call("$base/post method:post action=check");
is( $q->{method}, 'POST', 'POST' );
is( $q->{body}, 'action=check', 'POST: form data' );
($r, $q) = call("$base/text length:0 method:post username=franzi&password=LoxBerryIsCool");
is( $q->{body}, 'username=franzi&password=LoxBerryIsCool', 'POST: form data with several fields' );
ok( !exists $r->{'my/topic'}, 'length:0 suppresses the page' );
is( $r->{'my/topic/_httpstatus'}, 200, 'length:0 still sends the status' );
my $json = '{ "data":"value", "moredata":"another value" }';
(undef, $q) = call("$base/post method:post content-type:application/json;charset=UTF-8 $json");
is( $q->{body}, $json, 'POST: JSON with spaces' );
is( $q->{type}, 'application/json;charset=UTF-8', 'POST: content type' );
(undef, $q) = call("$base/post METHOD:PUT content-type:text/plain start: a:b timeout:5");
is( $q->{method}, 'PUT', 'PUT' );
is( $q->{body}, 'a:b timeout:5', 'PUT: text that looks like an option belongs to the data' );
(undef, $q) = call("$base/post method:post");
is( $q->{body}, '', 'POST without data' );

# Results that got lost
($r) = call("$base/zero");
is( $r->{'my/topic'}, '0', 'the answer 0 is a value' );
($r) = call("$base/empty");
ok( !exists $r->{'my/topic'}, 'no value for an empty answer' );
is( $r->{'my/topic/_httpstatus'}, 200, 'but the status' );
($r) = call("$base/latin1");
like( $r->{'my/topic'} // '', qr/^Bew.lkt$/, 'page that is not UTF-8' );
($r) = call("$base/umlaut");
like( $r->{'my/topic'} // '', qr/^x{2499}/, 'page cut within a character' );
($r) = call("http://127.0.0.1:1/ timeout:2");
is( $r->{'my/topic/_httpstatus'}, 0, 'no connection: status 0' );
ok( !exists $r->{'my/topic'}, 'no connection: no value' );

done_testing();
