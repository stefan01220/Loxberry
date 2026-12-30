#!/usr/bin/env perl
# libs/phplib/loxberry_system.php: CloudDNS, language and time, compared with LoxBerry::System
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use IO::Socket::INET;
use JSON;

my $repo  = abs_path("$FindBin::Bin/../../..");
my $home  = abs_path( tempdir( CLEANUP => 1 ) );
my $cache = "$home/log/system_tmpfs/clouddns_cache.json";
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs) );

sub write_file {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close $fh;
}

# Fake CloudDNS server: always answers with the content of answer.json
my $probe = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1' ) or die "port: $!";
my $port = $probe->sockport;
close $probe;
write_file( "$home/dns.php", "<?php readfile('$home/answer.json');" );
my $pid = fork() // die "fork: $!";
if ( !$pid ) {
	open( STDOUT, '>', "$home/dns.log" );
	open( STDERR, '>&', \*STDOUT );
	exec( 'php', '-S', "127.0.0.1:$port", "$home/dns.php" );
	exit 1;
}
for ( 1 .. 50 ) {
	last if IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port );
	select( undef, undef, undef, 0.1 );
}
END { if ($pid) { local $?; kill 'TERM', $pid; waitpid $pid, 0; } }

sub run {
	my (@cmd) = @_;
	local $ENV{LBHOMEDIR} = $home;
	open( my $pipe, '-|', @cmd ) or die "$cmd[0]: $!";
	local $/;
	my $out = <$pipe>;
	close $pipe;
	return $out // '';
}

sub php {
	my ($code) = @_;
	return run( 'php', '-d', "include_path=$repo/libs/phplib", '-d', 'display_errors=stderr', '-d', "error_log=$home/php.log",
		'-r', "require 'loxberry_system.php'; $code" );
}

sub uri_php  { return php('echo LBSystem::get_miniservers()[1]["FullURI"];'); }
sub uri_perl { return run( $^X, "-I$repo/libs/perllib", '-MLoxBerry::System', '-e', 'my %m = LoxBerry::System::get_miniservers(); print $m{1}{FullURI};' ); }

for my $case (
	[ 'https, IPv6', 1, '[2001:db8::1]:50080',   '[2001:db8::1]:50443',   'https://u:p@[2001:db8::1]:50443' ],
	[ 'https, IPv4', 1, '192.0.2.1:50080',       '192.0.2.1:50443',       'https://u:p@192.0.2.1:50443' ],
	[ 'http, IPv6',  0, '[2001:db8::1]:50080',   '[2001:db8::1]:50443',   'http://u:p@[2001:db8::1]:50080' ],
	[ 'http, IPv4',  0, '192.0.2.1:50080',       '192.0.2.1:50443',       'http://u:p@192.0.2.1:50080' ],
) {
	my ( $name, $https, $ip, $iphttps, $expected ) = @$case;
	write_file( "$home/config/system/general.json", encode_json( {
		Base       => { Clouddnsuri => "127.0.0.1:$port", Version => '4.0.0', Lang => 'de' },
		Timeserver => { Timezone => 'Europe/Berlin' },
		Miniserver => { 1 => { Name => 'MS', Ipaddress => '', Admin => 'u', Pass => 'p', Credentials => 'u:p', Port => 80, Porthttps => 443,
			Preferhttps => $https, Useclouddns => 1, Cloudurl => '504F94000000' } },
	} ) );
	write_file( "$home/answer.json", encode_json( { IP => $ip, IPHTTPS => $iphttps } ) );
	unlink $cache;
	is( uri_php(),  $expected, "CloudDNS $name: PHP" );
	is( uri_perl(), $expected, "CloudDNS $name: Perl with the cache written by PHP" );
	unlink $cache;
	is( uri_perl(), $expected, "CloudDNS $name: Perl" );
}

is( php('$_POST["lang"] = "en"; echo LBSystem::lblanguage();'), 'en', 'language from post data' );
is( php('$_GET["lang"] = "fr"; echo LBSystem::lblanguage();'),  'fr', 'language from the query string' );
is( php('$_GET["lang"] = ""; echo LBSystem::lblanguage();'),    'de', 'empty language: the one of the system' );
is( php('echo LBSystem::lblanguage();'),                        'de', 'no language: the one of the system' );
like( php('echo currtime("iso");'), qr/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4}$/, 'currtime iso' );

done_testing();
