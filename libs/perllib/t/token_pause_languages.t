#!/usr/bin/env perl
# Token authentication (#1211): how often do Perl, PHP and Python ask the Miniserver if
# something is wrong? Every failure is remembered for all processes and languages.
# The fake Miniserver on 127.0.0.1 checks signatures and passwords and counts.
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use Digest::SHA qw(hmac_sha256_hex sha256_hex);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use IO::Socket::INET;
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
my $shm  = "$home/shm";
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs shm libs) );
my ( $general, $tokens, $pause ) =
	( "$home/config/system/general.json", "$home/data/system/tokens.json", "$shm/loxberry_token_pause.json" );
$pause = "$shm/loxberry_token_pause_$>.json" if $> != 0 and $> != ( getpwnam('loxberry') // -1 );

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

# Copies of the libraries that use $shm instead of the RAM disk
system( 'cp', '-r', "$repo/libs/perllib", "$repo/libs/phplib", "$repo/libs/pythonlib", "$home/libs/" ) == 0 or die 'cp';
for my $file ( 'perllib/LoxBerry/Auth.pm', 'phplib/loxberry_auth.php', 'pythonlib/loxberry/auth.py' ) {
	my $source = read_file("$home/libs/$file");
	ok( $source =~ s{(['"])/run/shm\1, \1/dev/shm\1}{$1$shm$1, $1$shm$1}, "$file uses the RAM disk" );
	write_file( "$home/libs/$file", $source );
}

##### The Miniserver #####
my $http = IO::Socket::INET->new( Listen => 50, LocalAddr => '127.0.0.1' ) or die "http: $!";
my ( $modefile, $httplog, $valid ) = ( "$home/mode.json", "$home/http.log", "$home/valid" );
my $pid = fork() // die "fork: $!";
if ( !$pid ) {
	my ( %keys, $n );
	my $signed = sub {   # every key is good for one signature
		my ( $text, $given ) = @_;
		my ($key) = grep { hmac_sha256_hex( $text, pack( 'H*', $_ ) ) eq $given } keys %keys;
		return $key && delete $keys{$key};
	};
	while ( my $client = $http->accept ) {
		my ($path) = ( <$client> // '' ) =~ m{^GET (\S+)};
		my $basic = '';
		while ( my $line = <$client> ) {
			$basic = $1 if $line =~ /^Authorization: Basic (\S+)/i;
			last if $line =~ /^\r?\n$/;
		}
		my $mode = decode_json( read_file($modefile) );
		my ( $kind, $status, $value ) = ( 'other', 200, undef );
		if ( $path =~ m{^/jdev/cfg/api} ) {
			$kind  = 'api';
			$value = sprintf q({'snr': '50:4F:94:00:00:01', 'version':'%s'}), $mode->{firmware} // '17.1.7.3';
		}
		elsif ( $path =~ m{^/jdev/sys/getkey2/} ) {
			$kind   = 'getkey2';
			$status = $mode->{getkey2} // 200;
			my $key = sha256_hex( $$ . ++$n );
			$keys{$key} = 1;
			$value = { key => $key, salt => '41B0A8F1', hashAlg => 'SHA256' };
		}
		elsif ( $path =~ m{^/jdev/sys/gettoken/([^/]+)} ) {
			select( undef, undef, undef, $mode->{slow} ) if $mode->{slow};
			my $hash = uc sha256_hex( ( $mode->{password} // 'secret' ) . ':41B0A8F1' );
			if ( $signed->( "loxberry:$hash", $1 ) ) {
				$kind = 'gettoken';
				my $token = 'TOK' . ++$n;
				open( my $fh, '>>', $valid );
				print $fh "$token\n";
				close $fh;
				$value = { token => $token, tokenRights => $mode->{rights} // 1924,
					validUntil => time - 1230768000 + ( $mode->{lifetime} // 90 * 86400 ) };
			}
			else { ( $kind, $status ) = ( 'refused', 401 ); }
		}
		elsif ( $path =~ m{^/jdev/sys/refreshjwt/} ) { ( $kind, $status ) = ( 'refresh', 401 ); }
		elsif ( $path =~ /autht=([0-9a-f]+)/ ) {
			my $given = $1;
			if ( grep { $signed->( $_, $given ) } split( /\n/, read_file($valid) ) ) {
				$status = $mode->{command} // 200;
				$kind   = $status == 200 ? 'token' : "token$status";
			}
			else { ( $kind, $status ) = ( 'refused', 401 ); }
		}
		elsif ($basic) {
			require MIME::Base64;
			$status = $mode->{getkey2} if $mode->{getkey2};
			$status = 401 if MIME::Base64::decode_base64($basic) ne 'loxberry:' . ( $mode->{password} // 'secret' );
			$kind   = $status == 401 ? 'refused' : 'basic';
		}
		else { ( $kind, $status ) = ( 'challenge', 401 ); }   # LWP asks without a password first

		open( my $log, '>>', $httplog );
		print $log "$kind\n";
		close $log;
		my $body = $status != 200 ? '<html/>'
			: defined $value ? encode_json( { LL => { code => 200, value => $value } } )
			: '<LL control="x" value="7" Code="200"/>';
		print $client "HTTP/1.0 $status X\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: ", length($body), "\r\n\r\n$body";
		close $client;
	}
	exit 0;
}
END { if ($pid) { local $?; kill 'KILL', $pid; waitpid $pid, 0; } }

##### LoxBerry #####
# Another name changes the size of the file, like saving the page changes its time
sub configure {
	my ( $name, $password ) = @_;
	my %ms = ( Ipaddress => '127.0.0.1', Admin => 'loxberry', Pass => $password, Credentials => "loxberry:$password",
		Admin_raw => 'loxberry', Pass_raw => $password, Credentials_raw => "loxberry:$password",
		Port => $http->sockport, Porthttps => 443, Preferhttps => 0, Useclouddns => 0 );
	write_file( $general, encode_json( {
		Base       => { Version => '5.0.0', Lang => 'en', Clouddnsuri => 'x' },
		Timeserver => { Timezone => 'Europe/Berlin' },
		Miniserver => { 1 => { %ms, Name => 'Basic' }, 2 => { %ms, Name => $name, Authmethod => 'token' } },
	} ) );
}

$ENV{LBHOMEDIR}  = $home;
$ENV{PYTHONPATH} = "$home/libs/pythonlib";
my $command = '/dev/sps/io/VI1/7';
my %run = (
	Perl => sub { ( $^X, "-I$home/libs/perllib", '-MLoxBerry::IO', '-e',
		"for (1..$_[1]) { my (\$v) = mshttp_call($_[0], '$command'); print \$v // '-'; }" ) },
	PHP => sub { ( 'php', '-d', "include_path=$home/libs/phplib", '-r', "require 'loxberry_system.php'; require 'loxberry_io.php';"
		. "for (\$i = 0; \$i < $_[1]; \$i++) { echo mshttp_call($_[0], '$command')[0] ?? '-'; }" ) },
	Python => sub { ( 'python3', '-c', "from loxberry import io\n"
		. "for i in range($_[1]): print(io.mshttp_call($_[0], '$command')[0] or '-', end='')" ) },
);
# Not in the package lists of Debian 11 and 12
if ( system("python3 -c 'import requests' 2>/dev/null") != 0 ) {
	diag('Python: skipped, python3-requests is missing');
	delete $run{Python};
}

# Starts one process per command at the same time, returns what they print
sub processes {
	my @fhs = map {
		open( my $fh, '-|', 'sh', '-c', 'exec "$@" 2>>"$0"', "$home/stderr.log", @$_ ) or die $!;
		$fh;
	} @_;
	return join '', map { my $fh = $_; join '', <$fh> } @fhs;
}

sub mode { write_file( $modefile, encode_json( {@_} ) ); write_file( $httplog, '' ); }

# { kind => number of requests } without the ones for LWP
sub requests {
	my %count;
	$count{$_}++ for grep { $_ ne 'challenge' } split( /\n/, read_file($httplog) );
	return \%count;
}

sub fresh {
	unlink $pause, $tokens;
	rmdir $tokens;
	write_file( $valid, '' );
	configure( 'Token', 'secret' );
}

# The pauses end, or have ended a while ago
sub pause_over {
	my $data = decode_json( read_file($pause) );
	$_->{until} = time - 1 for values %$data;
	write_file( $pause, encode_json($data) );
}

# 10 calls in 2 processes. $warm: with a stored token that is not valid any more
sub ten_calls {
	my ( $lang, $ms, $warm, @mode ) = @_;
	fresh();
	if ($warm) { mode(); processes( [ $run{$lang}->( $ms, 1 ) ] ); write_file( $valid, '' ); }
	mode(@mode);
	return map { processes( [ $run{$lang}->( $ms, 5 ) ] ) } 1 .. 2;
}

my ( $none, $all ) = ( '-' x 10, '7' x 10 );
for my $lang ( sort keys %run ) {
	is( join( '', ten_calls( $lang, 2, 0 ) ), $all, "$lang, no problem: all values" );
	is_deeply( requests(), { api => 1, gettoken => 1, getkey2 => 11, token => 10 }, "$lang, no problem: one token" );
	ok( !-e $pause, "$lang, no problem: nothing is remembered" );

	is( join( '', ten_calls( $lang, 1, 0, password => 'new' ) ), $none, "$lang, Basic Auth, wrong password: no value" );
	is_deeply( requests(), { refused => 10 }, "$lang, Basic Auth, wrong password: unchanged" );

	# 1. Wrong password
	is( join( '', ten_calls( $lang, 2, 0, password => 'new' ) ), $none, "$lang, wrong password: no value" );
	is_deeply( requests(), { api => 1, getkey2 => 1, refused => 1 }, "$lang, wrong password: one refused login" );
	is( sprintf( '%o', ( stat $pause )[2] & 07777 ), '600', "$lang, pause: only for the owner" );
	unlike( read_file($pause), qr/secret/, "$lang, pause: without the password" );
	ten_calls( $lang, 2, 1, password => 'new' );
	is( requests()->{refused}, 2, "$lang, wrong password and a revoked token: two refused logins" );
	unlike( read_file($tokens), qr/TOK/, "$lang, wrong password: the refused token is dropped" );

	for my $minutes ( 2, 4, 8, 15, 15 ) {
		pause_over();
		mode( password => 'new' );
		processes( map { [ $run{$lang}->( 2, 3 ) ] } 1 .. 4 );
		is( requests()->{refused}, 1, "$lang, after the pause: only one of 4 processes tries again" );
		my ($entry) = values %{ decode_json( read_file($pause) ) };
		cmp_ok( abs( $entry->{until} - time - $minutes * 60 ), '<', 20, "$lang, after the pause: next one is $minutes minutes" );
	}
	configure( 'Token, saved', 'new' );
	mode( password => 'new' );
	is( processes( [ $run{$lang}->( 2, 5 ) ] ), '77777', "$lang, new password saved: values at once" );
	is( requests()->{refused}, undef, "$lang, new password saved: no refused login" );

	# 2. No usable token: Basic Auth, and not one more token per call
	for my $case (
		[ 'missing right',     { api => 1, getkey2 => 1, gettoken => 1 }, rights => 4 ],
		[ 'firmware too old',  { api => 1 }, firmware => '10.0.1.1' ],
		[ 'command gets 401',  { api => 1, getkey2 => 2, gettoken => 1, token401 => 1 }, command => 401 ],
		[ 'command gets 403',  { api => 1, getkey2 => 2, gettoken => 1, token403 => 1 }, command => 403 ],
	) {
		my ( $name, $requests, @mode ) = @$case;
		is( join( '', ten_calls( $lang, 2, 0, @mode ) ), $all, "$lang, $name: all values" );
		is_deeply( requests(), { %$requests, basic => 10 }, "$lang, $name: one attempt" );
	}
	is( join( '', ten_calls( $lang, 2, 0, lifetime => -86400 ) ), $all, "$lang, wrong clock: all values" );
	is_deeply( requests(), { api => 1, gettoken => 1, getkey2 => 11, token => 10 }, "$lang, wrong clock: one token" );

	is( join( '', ten_calls( $lang, 2, 0, lifetime => 3 * 86400 ) ), $all, "$lang, renewal: all values" );
	pause_over();
	mode();
	is( join( '', map { processes( [ $run{$lang}->( 2, 5 ) ] ) } 1 .. 2 ), $all, "$lang, renewal refused: all values" );
	is_deeply( requests(), { refresh => 1, getkey2 => 11, token => 10 }, "$lang, renewal refused: one attempt" );
	my ($renewal) = values %{ decode_json( read_file($pause) ) };
	cmp_ok( $renewal->{until} - time, '>', 60, "$lang, renewal refused: next one after a pause" );

	fresh();
	mkdir $tokens;   # cannot be written, not even by root
	mode();
	is( join( '', map { processes( [ $run{$lang}->( 2, 5 ) ] ) } 1 .. 2 ), $all, "$lang, no token store: all values" );
	is( requests()->{gettoken}, 1, "$lang, no token store: one token" );

	# 3. Time limit
	is( join( '', ten_calls( $lang, 2, 0, slow => 1.5 ) ), $all, "$lang, gettoken takes 1.5 s: all values" );
	is_deeply( requests(), { api => 1, gettoken => 1, getkey2 => 11, token => 10 }, "$lang, gettoken takes 1.5 s: one token, no Basic Auth" );

	# Locked out: no additional requests with Basic Auth
	is( join( '', ten_calls( $lang, 2, 1, getkey2 => 429 ) ), $none, "$lang, HTTP 429: no value" );
	is_deeply( requests(), { getkey2 => 10 }, "$lang, HTTP 429: as many requests as with Basic Auth" );

	# The pause cannot be stored
	fresh();
	mkdir $pause;
	mode( password => 'new' );
	is( processes( [ $run{$lang}->( 2, 5 ) ] ), '-----', "$lang, pause cannot be stored: no value" );
	is( requests()->{refused}, 1, "$lang, pause cannot be stored: still remembered in the process" );
	rmdir $pause;
}

# One file for all languages
for my $first ( sort keys %run ) {
	fresh();
	mode( password => 'new' );
	processes( [ $run{$first}->( 2, 1 ) ] );
	processes( map { [ $run{$_}->( 2, 5 ) ] } sort keys %run );
	is( requests()->{refused}, 1, "wrong password seen by $first: the others do not ask" );
}

# The first language drops the only token, the others use the same tokens.json afterwards
for my $first ( sort keys %run ) {
	for my $then ( grep { $_ ne $first } sort keys %run ) {
		ten_calls( $first, 2, 1, password => 'new' );
		configure( 'Token, saved', 'new' );
		is( processes( [ $run{$then}->( 2, 5 ) ] ), '77777', "token dropped by $first, new password saved: values with $then" );
		ten_calls( $first, 2, 1, rights => 4 );
		is( processes( [ $run{$then}->( 2, 5 ) ] ), '77777', "token dropped by $first, missing right: values with $then" );
	}
}

# At the same time: at most the login each process has already started
fresh();
mode( password => 'new' );
my @many = map { [ $run{$_}->( 2, 25 ) ] } ( sort keys %run ) x 2;
processes(@many);
cmp_ok( requests()->{refused}, '<=', scalar @many, @many . ' processes with 25 calls each: at most one refused login per process' );

# A daemon keeps the old password until it is restarted. It must not try it again after
# saving, and not stop the programs that have the new one.
fresh();
mode( password => 'new' );
my $call = "mshttp_call(2, '$command');";
open( my $daemon, '|-', 'sh', '-c', 'exec "$@" 2>>"$0"', "$home/stderr.log", $^X, "-I$home/libs/perllib", '-MLoxBerry::IO', '-e', "$call \$_ = <STDIN>; $call" ) or die $!;
for ( 1 .. 100 ) { last if -s $pause; select( undef, undef, undef, 0.1 ); }
configure( 'Token, saved', 'new' );
print $daemon "\n";
close $daemon;
is( requests()->{refused}, 1, 'daemon with the old password: no new attempt after saving' );
is( processes( [ $run{Perl}->( 2, 5 ) ] ), '77777', 'daemon with the old password: does not stop the others' );

diag( read_file("$home/stderr.log") ) if !Test::More->builder->is_passing;
done_testing();
