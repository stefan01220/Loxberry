#!/usr/bin/env perl
# msudp_send_mem and mshttp_send_mem as root: the memory file in /run/shm belongs to loxberry.
# With fs.protected_regular the kernel refuses to open such a file with O_CREAT.
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use Fcntl qw(O_RDWR O_CREAT);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use IO::Select;
use IO::Socket::INET;
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
my $shm  = "$home/shm";
my $user = 65534;    # any user but root, stands for loxberry
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs shm libs) );
chmod 0755,  $home;
chmod 01777, $shm;     # like /run/shm

plan skip_all => 'needs root' if $>;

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
	return scalar <$fh>;
}

write_file( "$shm/probe", 'x' );
chown $user, $user, "$shm/probe";
if ( sysopen( my $fh, "$shm/probe", O_RDWR | O_CREAT ) ) {
	plan skip_all => 'fs.protected_regular is off';
}

# Copies of the libraries that use $shm instead of /run/shm
system( 'cp', '-r', "$repo/libs/perllib", "$repo/libs/phplib", "$repo/libs/pythonlib", "$home/libs/" ) == 0 or die 'cp';
for my $file ( 'perllib/LoxBerry/IO.pm', 'phplib/loxberry_io.php', 'pythonlib/loxberry/io.py' ) {
	my $source = read_file("$home/libs/$file");
	ok( $source =~ s{/run/shm/}{$shm/}g, "$file uses /run/shm" );
	write_file( "$home/libs/$file", $source );
}

# The Miniserver: UDP and HTTP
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
		print $client "HTTP/1.0 200 OK\r\nContent-Length: " . length($body) . "\r\n\r\n$body";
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
my %code = (
	Perl => {
		udp  => sub { ( $^X, "-I$home/libs/perllib", '-MLoxBerry::IO', '-e', "LoxBerry::IO::msudp_send_mem(1, $port, 'T', 'Name', '$_[0]');" ) },
		http => sub { ( $^X, "-I$home/libs/perllib", '-MLoxBerry::IO', '-e', "LoxBerry::IO::mshttp_send_mem(1, 'Name', '$_[0]');" ) },
	},
	PHP => {
		udp  => sub { ( 'php', '-d', "include_path=$home/libs/phplib", '-r', "require 'loxberry_system.php'; require 'loxberry_io.php'; msudp_send_mem(1, $port, 'T', ['Name' => '$_[0]']);" ) },
		http => sub { ( 'php', '-d', "include_path=$home/libs/phplib", '-r', "require 'loxberry_system.php'; require 'loxberry_io.php'; mshttp_send_mem(1, 'Name', '$_[0]');" ) },
	},
	Python => {
		udp  => sub { ( 'python3', '-c', "from loxberry import io; io.msudp_send_mem(1, $port, 'T', {'Name': '$_[0]'})" ) },
		http => sub { ( 'python3', '-c', "from loxberry import io; io.mshttp_send_mem(1, {'Name': '$_[0]'})" ) },
	},
);

# Runs the code and returns what the Miniserver received
sub received {
	my ( $type, @cmd ) = @_;
	write_file( $httplog, '' );
	{
		local $ENV{LBHOMEDIR}  = $home;
		local $ENV{PYTHONPATH} = "$home/libs/pythonlib";
		open( my $olderr, '>&', \*STDERR ) or die $!;
		open( STDERR, '>>', "$home/stderr.log" ) or die $!;
		system(@cmd);
		open( STDERR, '>&', $olderr ) or die $!;
	}
	if ( $type eq 'http' ) {
		return join ',', read_file($httplog) =~ m{/dev/sps/io/Name/(\S+)}g;
	}
	my @values;
	while ( IO::Select->new($udp)->can_read(0.2) ) {
		$udp->recv( my $packet, 1024 );
		push @values, $packet =~ /Name\W?(\w+)/;
	}
	return join ',', @values;
}

# Not in the package lists of Debian 11 and 12
my $requests = system("python3 -c 'import requests' 2>/dev/null") == 0;

for my $lang ( sort keys %code ) {
	for my $type (qw(udp http)) {
		my $name    = "$lang, $type";
		if ( $name eq 'Python, http' and !$requests ) {
			diag("$name: skipped, python3-requests is missing");
			next;
		}
		my $memfile = $type eq 'udp' ? "$shm/msudp_mem_1_$port.json" : "$shm/mshttp_mem_1.json";
		my $run     = $code{$lang}{$type};
		unlink $memfile;

		is( received( $type, $run->('on') ), 'on', "$name: first value is sent" );
		ok( -s $memfile, "$name: memory file is created" );
		chown $user, $user, $memfile;    # there may be no user loxberry here

		is( received( $type, $run->('switched_off') ), 'switched_off', "$name: changed value is sent" );
		is( received( $type, $run->('on') ),           'on',           "$name: changed back, sent again" );
		is( received( $type, $run->('on') ),           '',             "$name: unchanged value is not sent" );
		ok( eval { decode_json( read_file($memfile) ) }, "$name: memory file is valid JSON" ) or diag $@;
	}
}

# LoxBerryJSON with lockexclusive
write_file( "$shm/lock.json", '{"a": 1}' );
chown $user, $user, "$shm/lock.json";
{
	local $ENV{PYTHONPATH} = "$home/libs/pythonlib";
	system( 'python3', '-c', "
from loxberry.json import LoxBerryJSON
with LoxBerryJSON() as j:
    d = j.open(filename='$shm/lock.json', lockexclusive=True)
    d['a'] = 2
    j.write()
" );
}
is( eval { decode_json( read_file("$shm/lock.json") )->{a} }, 2, 'LoxBerryJSON with lockexclusive writes the file' );

diag( read_file("$home/stderr.log") ) if !Test::More->builder->is_passing;
done_testing();
