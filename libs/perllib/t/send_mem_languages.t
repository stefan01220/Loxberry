#!/usr/bin/env perl
# msudp_send_mem and mshttp_send_mem: PHP, Perl, Python and the MQTT Gateway V1 use the same
# memory files, so each of them has to see what the others have sent (#1755, #1761).
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use IO::Select;
use IO::Socket::INET;
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
my $shm  = "$home/shm";
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs shm libs) );

sub write_file {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close $fh;
}

sub read_file {
	my ($file) = @_;
	open( my $fh, '<', $file ) or die "$file: $!";
	local $/;
	return scalar <$fh> // '';
}

# Copies of the libraries that use $shm instead of /run/shm
system( 'cp', '-r', "$repo/libs/perllib", "$repo/libs/phplib", "$repo/libs/pythonlib", "$home/libs/" ) == 0 or die 'cp';
for my $file ( 'perllib/LoxBerry/IO.pm', 'perllib/LoxBerry/MQTTGateway/IO.pm', 'phplib/loxberry_io.php', 'pythonlib/loxberry/io.py' ) {
	my $source = read_file("$home/libs/$file");
	ok( $source =~ s{/run/shm/}{$shm/}g, "$file uses /run/shm" );
	write_file( "$home/libs/$file", $source );
}

# The Miniserver: UDP and HTTP. An input with the name "Down" gets HTTP 503.
my $udp  = IO::Socket::INET->new( Proto => 'udp', LocalAddr => '127.0.0.1' ) or die "udp: $!";
my $http = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1' )    or die "http: $!";
my $httplog = "$home/http.log";
write_file( $httplog, '' );
my $pid = fork() // die "fork: $!";
if ( !$pid ) {
	while ( my $client = $http->accept ) {
		my $request = <$client> // '';
		while ( my $line = <$client> ) { last if $line =~ /^\r?\n$/; }
		open( my $log, '>>', $httplog );
		print $log $request;
		close $log;
		my $body = '<LL control="x" value="1" Code="200"/>';
		my $status = $request =~ m{/io/Down/} ? '503 Service Unavailable' : '200 OK';
		print $client "HTTP/1.0 $status\r\nContent-Length: " . length($body) . "\r\n\r\n$body";
		close $client;
	}
	exit 0;
}
END { if ($pid) { local $?; kill 'KILL', $pid; waitpid $pid, 0; } }

write_file( "$home/config/system/general.json", encode_json( {
	Base       => { Version => '4.0.0', Lang => 'en' },
	Timeserver => { Timezone => 'Europe/Berlin' },
	Miniserver => { 1 => { Name => 'MS', Ipaddress => '127.0.0.1', Admin => 'u', Pass => 'p', Credentials => 'u:p',
		Port => $http->sockport, Porthttps => 443, Preferhttps => 0, Useclouddns => 0 } },
} ) );

my $port = $udp->sockport;
my @perl = ( $^X, "-I$home/libs/perllib", '-MLoxBerry::IO' );
my @php  = ( 'php', '-d', "include_path=$home/libs/phplib", '-r' );
my $php  = "require 'loxberry_system.php'; require 'loxberry_io.php';";
my %code = (
	udp => {
		Perl   => sub { ( @perl, '-e', "LoxBerry::IO::msudp_send_mem(1, $port, 'T', '$_[0]', '$_[1]');" ) },
		PHP    => sub { ( @php, "$php msudp_send_mem(1, $port, 'T', ['$_[0]' => '$_[1]']);" ) },
		Python => sub { ( 'python3', '-c', "from loxberry import io; io.msudp_send_mem(1, $port, 'T', {'$_[0]': '$_[1]'})" ) },
	},
	http => {
		Perl    => sub { ( @perl, '-e', "LoxBerry::IO::mshttp_send_mem(1, '$_[0]', '$_[1]');" ) },
		PHP     => sub { ( @php, "$php mshttp_send_mem(1, '$_[0]', '$_[1]');" ) },
		Python  => sub { ( 'python3', '-c', "from loxberry import io; io.mshttp_send_mem(1, {'$_[0]': '$_[1]'})" ) },
		Gateway => sub { ( @perl, '-MLoxBerry::MQTTGateway::IO', '-e', "LoxBerry::MQTTGateway::IO::mshttp_send_mem2(1, '$_[0]', '$_[1]');" ) },
	},
);
$ENV{LBHOMEDIR}  = $home;
$ENV{PYTHONPATH} = "$home/libs/pythonlib";

# Runs the code and returns the values that the Miniserver received
sub received {
	my ( $type, $lang, $name, $value ) = @_;
	write_file( $httplog, '' );
	open( my $olderr, '>&', \*STDERR ) or die $!;
	open( STDERR, '>>', "$home/stderr.log" ) or die $!;
	system( $code{$type}{$lang}->( $name, $value ) );
	open( STDERR, '>&', $olderr ) or die $!;
	if ( $type eq 'http' ) {
		( my $log = read_file($httplog) ) =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
		return join ',', $log =~ m{/dev/sps/io/\Q$name\E/(\S+)}g;
	}
	my @values;
	while ( IO::Select->new($udp)->can_read(0.2) ) {
		$udp->recv( my $packet, 1024 );
		push @values, $packet =~ /\Q$name\E\W?(\w+)/;
	}
	return join ',', @values;
}

sub forget { unlink glob("$shm/*"); }

# Not in the package lists of Debian 11 and 12
if ( system("python3 -c 'import requests' 2>/dev/null") != 0 ) {
	diag('Python, http: skipped, python3-requests is missing');
	delete $code{http}{Python};
}

for my $type ( sort keys %code ) {
	for my $first ( sort keys %{ $code{$type} } ) {
		for my $second ( sort keys %{ $code{$type} } ) {
			next if $first eq $second;
			my $pair = "$type, $first and $second";
			forget();
			is( received( $type, $first,  'Name', 'on' ),  'on',  "$pair: first value" );
			is( received( $type, $second, 'Name', 'off' ), 'off', "$pair: changed by the second" );
			is( received( $type, $first,  'Name', 'on' ),  'on',  "$pair: changed back by the first" );
			is( received( $type, $second, 'Name', 'on' ),  '',    "$pair: unchanged value is not sent" );
		}
	}
}

for my $lang ( sort keys %{ $code{http} } ) {
	# The time stamps in the same file are kept, whatever the name of the input is
	forget();
	is( received( 'http', $lang, 'Main', 'on' ), 'on', "$lang, input Main: is sent" );
	is( received( 'http', $lang, 'Main', 'on' ), 'on', "$lang, input Main: is always sent" );
	is( ref( decode_json( read_file("$shm/mshttp_mem_1.json") )->{Main} ), 'HASH', "$lang, input Main: time stamps are kept" );

	# The file of an older version that stored the value there
	write_file( "$shm/mshttp_mem_1.json", '{"Main": "on"}' );
	is( received( 'http', $lang, 'Name', 'on' ), 'on', "$lang, value instead of the time stamps: next value is sent" );
	is( received( 'http', $lang, 'Name', 'on' ), '',   "$lang, value instead of the time stamps: and remembered" );

	# A value that did not reach the Miniserver
	is( received( 'http', $lang, 'Down', 'on' ), 'on', "$lang, HTTP 503: is sent" );
	is( received( 'http', $lang, 'Down', 'on' ), 'on', "$lang, HTTP 503: is sent again" );
	is( received( 'http', $lang, 'Name', 'on' ), '',   "$lang, HTTP 503: other values are remembered" );
}

# Umlauts in the name: the file stays UTF-8, and all recognize the input
for my $type ( sort keys %code ) {
	for my $first ( sort keys %{ $code{$type} } ) {
		forget();
		received( $type, 'PHP', 'Start', 'on' );    # PHP sends everything again as long as the uptime of the Miniserver is unknown
		is( received( $type, $first, 'Zähler', 'on' ), 'on', "$type, umlaut, $first: is sent" );
		for my $next ( ( grep { $_ ne $first } sort keys %{ $code{$type} } ), $first ) {
			is( received( $type, $next, 'Other', $next ), $next, "$type, umlaut, first $first, then $next: another value is sent" );
			is( received( $type, $next, 'Zähler', 'on' ), '', "$type, umlaut, first $first, then $next: unchanged value is not sent" );
		}
		my ($file) = glob("$shm/*");
		ok( utf8::decode( my $content = read_file($file) ), "$type, umlaut, $first: file is UTF-8" );
	}
}

# A file with Latin-1 umlauts, written by an older version
if ( $code{http}{Python} ) {
	write_file( "$shm/mshttp_mem_1.json", qq({"Main": {"timestamp": 1}, "Z\xe4hler": "on"}) );
	is( received( 'http', 'Python', 'Name', 'on' ), 'on', 'Python, Latin-1 file: value is sent' );
	is( received( 'http', 'Python', 'Name', 'on' ), '',   'Python, Latin-1 file: value is remembered' );
}

forget();
is( received( 'http', 'PHP', '7', 'on' ), 'on', 'numeric name: is sent' );
is( received( 'http', 'PHP', '7', 'on' ), '',   'numeric name: unchanged value is not sent' );

# PHP: the file of an older version, and all values are sent again after an hour
my $mem = decode_json( read_file("$shm/mshttp_mem_1.json") );
$mem->{Params} = { Old => 'on' };
write_file( "$shm/mshttp_mem_1.json", encode_json($mem) );
is( received( 'http', 'PHP', 'Old', 'on' ), 'on', 'old file: value is sent' );
is( received( 'http', 'PHP', 'Old', 'on' ), '',   'old file: value is remembered' );
$mem = decode_json( read_file("$shm/mshttp_mem_1.json") );
$mem->{Main}{timestamp} -= 4000;
write_file( "$shm/mshttp_mem_1.json", encode_json($mem) );
is( received( 'http', 'PHP', 'Old', 'on' ), 'on', 'after an hour: value is sent again' );
is_deeply( [ sort keys %{ decode_json( read_file("$shm/mshttp_mem_1.json") ) } ], [ 'Main', 'Old' ], 'after an hour: old entries are gone' );

diag( read_file("$home/stderr.log") ) if !Test::More->builder->is_passing;
done_testing();
