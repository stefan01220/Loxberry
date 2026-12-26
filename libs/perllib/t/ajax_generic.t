#!/usr/bin/env perl
# webfrontend/htmlauth/system/ajax/ajax-generic.php, called over HTTP
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use HTTP::Tiny;
use IO::Socket::INET;
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
my $cfgfile = "$home/config/plugins/demo/demo.json";

make_path( map { "$home/$_" } qw(config/system config/plugins/demo data/system log/system_tmpfs libs) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
symlink( "$repo/libs/phplib", "$home/libs/phplib" ) or die "phplib: $!";
write_file( "$home/data/system/plugindatabase.json", '{"plugins":{}}' );

my $probe = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1' ) or die "port: $!";
my $port = $probe->sockport;
close $probe;

my $pid = fork() // die "fork: $!";
if ( !$pid ) {
	$ENV{LBHOMEDIR} = $home;
	$ENV{LBSCONFIG} = "$home/config/system";
	$ENV{LBPCONFIG} = "$home/config/plugins";
	open( STDOUT, '>', "$home/server.log" );
	open( STDERR, '>&', \*STDOUT );
	exec( 'php', '-d', "include_path=$home/libs/phplib", '-d', 'display_errors=0', '-d', 'log_errors=1',
		'-S', "127.0.0.1:$port", '-t', "$repo/webfrontend/htmlauth/system/ajax" );
	exit 1;
}
for ( 1 .. 50 ) {
	last if IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port );
	select( undef, undef, undef, 0.1 );
}
END { if ($pid) { local $?; kill 'TERM', $pid; waitpid $pid, 0; } }

sub write_file {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close $fh;
}

# The config file is set to $before (undef = no file), returns HTTP status and the file afterwards
sub save {
	my ( $before, $query, $data ) = @_;
	unlink $cfgfile;
	write_file( $cfgfile, $before ) if defined $before;
	my $url  = "http://127.0.0.1:$port/ajax-generic.php?file=LBPCONFIG/demo/demo.json&write$query";
	my $http = HTTP::Tiny->new( timeout => 10 );
	my $res  = ref $data
		? $http->post( $url, { headers => { 'Content-Type' => 'application/json' }, content => encode_json($data) } )
		: $http->post( $url, { headers => { 'Content-Type' => 'application/x-www-form-urlencoded' }, content => $data } );
	open( my $fh, '<', $cfgfile ) or return ( $res->{status}, undef );
	local $/;
	return ( $res->{status}, scalar <$fh> );
}

sub check {
	my ( $name, $expected, $status, $content ) = @_;
	is( $status, 200, "$name: HTTP status" );
	is_deeply( eval { decode_json( $content // '' ) }, $expected, "$name: file" );
}

my $old = '{"MAIN":{"a":"1","b":"2"},"EMPTY":{}}';

check( 'merge into a section', { MAIN => { a => '1', b => '3' }, EMPTY => {} }, save( $old, '&section=MAIN', { b => '3' } ) );
check( 'merge into a new section', { MAIN => { a => '1', b => '2' }, EMPTY => {}, NEW => { c => '4' } },
	save( $old, '&section=NEW', { c => '4' } ) );
check( 'new section, no file', { NEW => { c => '4' } }, save( undef, '&section=NEW', { c => '4' } ) );
check( 'new section, empty file', { NEW => { c => '4' } }, save( '', '&section=NEW', { c => '4' } ) );
check( 'no section, empty file', { c => '4' }, save( '', '', { c => '4' } ) );
check( 'form data into a section', { MAIN => { a => '1', b => '3' }, EMPTY => {} }, save( $old, '&section=MAIN', 'b=3' ) );
check( 'a list into a section', { MAIN => { a => '1', b => '2' }, EMPTY => {}, LIST => [ 1, 2 ] },
	save( $old, '&section=LIST&replace', [ 1, 2 ] ) );
check( 'an empty object stays an object', { MAIN => { a => '1', b => '2', sub => {} }, EMPTY => {} },
	save( $old, '&section=MAIN', { sub => {} } ) );
check( 'replace a damaged file', { c => '4' }, save( '{"MAIN":', '&replace', { c => '4' } ) );

for my $query ( '', '&section=MAIN', '&section=MAIN&replace' ) {
	my ( $status, $content ) = save( '{"MAIN":', $query, { c => '4' } );
	is( $status, 500, "damaged file, write$query: HTTP status" );
	is( $content, '{"MAIN":', "damaged file, write$query: not overwritten" );
}

done_testing();
