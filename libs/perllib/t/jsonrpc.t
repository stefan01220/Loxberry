#!/usr/bin/env perl
# webfrontend/htmlauth/system/jsonrpc.php and LoxBerry\JsonRpcApi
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

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs libs) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
symlink( "$repo/libs/phplib", "$home/libs/phplib" ) or die "phplib: $!";
open( my $fh, '>', "$home/data/system/plugindatabase.json" ) or die $!;
print $fh '{"plugins":{"0123":{"md5":"0123","name":"demo","folder":"demofolder","title":"Demo","version":"1.0.0",'
	. '"author_name":"Test","author_email":"test@example.org"}}}';
close $fh;

# Sends a request, returns the decoded answer (undef if it is no JSON)
sub rpc {
	my ($request) = @_;
	local $ENV{LBHOMEDIR} = $home;
	open( my $pipe, '-|', 'php', '-d', "include_path=$home/libs/phplib", '-d', 'display_errors=stderr',
		'-d', "error_log=$home/php.log", "$repo/webfrontend/htmlauth/system/jsonrpc.php", encode_json($request) ) or die "php: $!";
	local $/;
	my $answer = <$pipe>;
	close $pipe;
	return eval { decode_json( $answer // '' ) };
}

sub call {
	my ( $id, $method, @params ) = @_;
	return { jsonrpc => '2.0', id => $id, method => $method, params => \@params };
}

my $answer = rpc( call( 1, 'strtoupper', 'abc' ) );
is( $answer->{result}, 'ABC', 'result of a function' );

$answer = rpc( call( 2, 'getdirs', 'demo' ) );
is( $answer->{result}{lbplogdir},    "$home/log/plugins/demofolder",    'getdirs: log folder of a plugin' );
is( $answer->{result}{lbpconfigdir}, "$home/config/plugins/demofolder", 'getdirs: config folder of a plugin' );

$answer = rpc( call( 3, 'file_exists', '/does/not/exist' ) );
is( $answer->{id}, 3, 'function returns false: there is an answer' );
is( $answer->{error}{message}, 'file_exists returned false', 'function returns false: it is an error' );

$answer = rpc( call( 4, 'var_dump', 5 ) );
is( $answer->{id}, 4, 'function prints text: there is an answer' );
like( $answer->{result}, qr/int\(5\)/, 'function prints text: the text is the result' );

$answer = rpc( [ call( 5, 'var_dump', 6 ) ] );
is( ref $answer, 'ARRAY', 'batch: the answer is an array' );
like( $answer->[0]{result}, qr/int\(6\)/, 'batch: the printed text is the result' );

$answer = rpc( call( '007', 'var_dump', 5 ) );
is( $answer->{jsonrpc}, '2.0', 'function prints text: the version is still 2.0' );
is( $answer->{id}, '007', 'function prints text: the id is not changed' );

$answer = rpc( [ call( 7, 'var_dump', 5 ), call( 8, 'strtoupper', '007' ) ] );
is( $answer->[1]{result}, '007', 'batch: the other results are not changed' );

$answer = rpc( call( 6, 'does_not_exist' ) );
is( $answer->{error}{code}, -32601, 'unknown function: method not found' );

done_testing();
