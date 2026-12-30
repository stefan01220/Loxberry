#!/usr/bin/env perl
# LoxBerry::System: a damaged CloudDNS cache must not stop get_miniservers (#1683)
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

sub read_cache {
	open( my $fh, '<', $cache ) or return;
	local $/;
	return eval { decode_json(<$fh>) };
}

# Fake CloudDNS server: sends the content of the file "answer", or an error without it
my $server = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1' ) or die "port: $!";
my $port   = $server->sockport;
my $pid    = fork() // die "fork: $!";
if ( !$pid ) {
	while ( my $client = $server->accept ) {
		while ( my $line = <$client> ) { last if $line =~ /^\r?\n$/ }
		if ( open( my $fh, '<', "$home/answer" ) ) {
			local $/;
			print $client "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n", <$fh>;
		}
		else {
			print $client "HTTP/1.0 500 Error\r\n\r\n";
		}
		close $client;
	}
	exit 0;
}
close $server;
END { if ($pid) { local $?; kill 'TERM', $pid; waitpid $pid, 0; } }

write_file( "$home/config/system/general.json", encode_json( {
	Base       => { Clouddnsuri => "127.0.0.1:$port", Version => '4.0.0', Lang => 'en' },
	Timeserver => { Timezone => 'Europe/Berlin' },
	Miniserver => { 1 => { Name => 'MS', Ipaddress => '', Admin => 'u', Pass => 'p', Credentials => 'u:p', Port => 80, Porthttps => 443,
		Preferhttps => 0, Useclouddns => 1, Cloudurl => '504F94000000' } },
} ) );

# Every call is a new process, like a script on the LoxBerry
sub address {
	local $ENV{LBHOMEDIR} = $home;
	open( my $pipe, '-|', $^X, "-I$repo/libs/perllib", '-MLoxBerry::System', '-e',
		'open STDERR, ">", "/dev/null"; my %m = LoxBerry::System::get_miniservers(); print "$m{1}{IPAddress} $m{1}{Port}";' ) or die "perl: $!";
	local $/;
	my $out = <$pipe>;
	close $pipe;
	return $out // '';
}

my %damaged = (
	'NUL bytes'      => "\0" x 64,
	'truncated file' => '{"504F94000000":{"IPAddress":"192.0',
	'array'          => '[]',
);

for my $kind ( sort keys %damaged ) {
	write_file( "$home/answer", '{"IP":"192.0.2.1:50080"}' );
	write_file( $cache, $damaged{$kind} );
	is( address(), '192.0.2.1 50080', "$kind: the address comes from CloudDNS" );
	my $content = read_cache();
	is( ref $content eq 'HASH' ? $content->{'504F94000000'}{IPAddress} : undef, '192.0.2.1', "$kind: the cache is valid again" );
	write_file( "$home/answer", '{"IP":"192.0.2.2:50080"}' );
	is( address(), '192.0.2.1 50080', "$kind: the next call uses the cache" );

	unlink "$home/answer";
	write_file( $cache, $damaged{$kind} );
	is( address(), '0.0.0.0 80', "$kind, CloudDNS does not answer: no address, but no crash" );
	is( ref read_cache(), 'HASH', "$kind, CloudDNS does not answer: the cache is valid again" );
}

# Unchanged: a good cache is used, and the entries of other Miniservers stay
write_file( "$home/answer", '{"IP":"192.0.2.1:50080"}' );
write_file( $cache, encode_json( { '504F94000000' => { IPAddress => '192.0.2.9', Port => 9, refresh_timestamp => time + 600 } } ) );
is( address(), '192.0.2.9 9', 'good cache: used' );
write_file( $cache, encode_json( { '504F94111111' => { IPAddress => '192.0.2.8', Port => 8, refresh_timestamp => time + 600 } } ) );
is( address(), '192.0.2.1 50080', 'good cache without this Miniserver: the address comes from CloudDNS' );
is( ( read_cache() || {} )->{'504F94111111'}{IPAddress}, '192.0.2.8', 'the entry of the other Miniserver stays' );
unlink "$home/answer";
write_file( $cache, '{}' );
is( address(), '0.0.0.0 80', 'good cache, CloudDNS does not answer: no address' );
write_file( "$home/answer", '{"IP":"192.0.2.1:50080"}' );
unlink $cache;
is( address(), '192.0.2.1 50080', 'no cache: the address comes from CloudDNS' );

done_testing();
