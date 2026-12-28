#!/usr/bin/env perl
# mqtt_set in Perl, PHP and Python after a pause in which the broker has closed
# the connection, after a restart of the broker and without a broker, and values
# that are sent right before the end of the script. PHP mqtt_connect called twice.
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use IO::Socket::INET;
use JSON;
use POSIX qw(WNOHANG);
use Time::HiRes qw(sleep time);

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
my ($mosquitto) = grep { -x } qw(/usr/sbin/mosquitto /usr/bin/mosquitto);
plan skip_all => 'needs mosquitto and mosquitto_sub' if !$mosquitto or !-x '/usr/bin/mosquitto_sub';

# The AppArmor profile of /usr/sbin/mosquitto does not allow a configuration in /tmp
copy( $mosquitto, "$home/mosquitto" ) or die "$home/mosquitto: $!";
chmod 0755, ( $mosquitto = "$home/mosquitto" );

my @pids;
END { local $?; for (@pids) { kill 'KILL', $_; waitpid $_, 0; } }

sub write_file {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close $fh;
}

sub read_file {
	my ($file) = @_;
	open( my $fh, '<', $file ) or return '';
	local $/;
	return scalar(<$fh>) // '';
}

sub wait_for { my ( $check, $seconds ) = @_; for ( 1 .. 10 * ( $seconds // 10 ) ) { return 1 if $check->(); sleep 0.1; } return 0; }

# Each broker has its own home directory with its configuration
sub broker {
	my ( $name, $tls ) = @_;
	my $dir = "$home/$name";
	make_path( map { "$dir/$_" } qw(config/system data/system log/system_tmpfs) );
	my $port = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1' )->sockport;
	my $tlsport = $tls ? IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1' )->sockport : 0;
	system("openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost -keyout $dir/key.pem -out $dir/cert.pem 2>/dev/null") if $tls;
	write_file( "$dir/config/system/general.json", encode_json( {
		Base => { Version => '4.0.0', Lang => 'en' }, Timeserver => { Timezone => 'Europe/Berlin' }, Miniserver => {},
		Mqtt => { Uselocalbroker => 'true', Brokerhost => 'localhost', Brokerport => "$port", Brokeruser => 'u', Brokerpass => 'p',
			Udpinport => '11884', Tlsenabled => $tls ? 'true' : 'false', Tlsport => $tlsport || 8883 },
	} ) );
	write_file( "$dir/mosquitto.conf", "allow_anonymous true\n" . ( $> ? '' : "user root\n" ) . "listener $port 127.0.0.1\n"
		. ( $tls ? "listener $tlsport 127.0.0.1\ncertfile $dir/cert.pem\nkeyfile $dir/key.pem\n" : '' ) );
	my $b = { dir => $dir, port => $port };
	start($b);
	return $b;
}

sub start {
	my ($b) = @_;
	$b->{pid} = fork() // die "fork: $!";
	if ( !$b->{pid} ) { open( STDERR, '>>', "$b->{dir}/mosquitto.log" ); exec $mosquitto, '-c', "$b->{dir}/mosquitto.conf"; }
	push @pids, $b->{pid};
	wait_for( sub { IO::Socket::INET->new("127.0.0.1:$b->{port}") } ) or die 'mosquitto does not start: ' . read_file("$b->{dir}/mosquitto.log");
}

sub stop { my ($b) = @_; kill 'TERM', $b->{pid}; waitpid $b->{pid}, 0; }

# Starts a script in the background, its output goes to a file
sub script {
	my ( $b, $lang, $code ) = @_;
	my $out = "$b->{dir}/$lang.out";
	my $pid = fork() // die "fork: $!";
	if ( !$pid ) {
		$ENV{LBHOMEDIR}  = $b->{dir};
		$ENV{PYTHONPATH} = "$repo/libs/pythonlib";
		open( STDOUT, '>', $out );
		open( STDERR, '>', "$out.err" );
		exec $^X, "-I$repo/libs/perllib", '-MLoxBerry::IO', '-e', "\$| = 1; $code" if $lang eq 'Perl';
		exec 'php', '-d', "include_path=$repo/libs/phplib", '-r', "require 'loxberry_system.php'; require 'loxberry_io.php'; $code" if $lang eq 'PHP';
		exec 'python3', '-u', '-c', "import time\nfrom loxberry import io\n$code";
	}
	push @pids, $pid;
	return { pid => $pid, out => $out };
}

# Waits for the end of the script, at most 30 seconds
sub finish {
	my ($s) = @_;
	return $? if wait_for( sub { waitpid( $s->{pid}, WNOHANG ) == $s->{pid} }, 30 );
	kill 'KILL', $s->{pid};
	waitpid $s->{pid}, 0;
	return 'does not end';
}

sub retained {
	my ($b) = @_;
	open( my $sub, '-|', 'mosquitto_sub', '-h', '127.0.0.1', '-p', $b->{port}, '-t', '#', '-W', '1', '-F', '%t' ) or die $!;
	chomp( my @topics = <$sub> );
	close $sub;
	return join ' ', sort @topics;
}

# A short keepalive time, so that the broker closes the connection after 3 seconds
my $php_short = '$GLOBALS["lbmqtt_object"]->mqtt->keepalive = 2; $GLOBALS["lbmqtt_object"]->mqtt->connect();';
my %pause = (
	Perl => 'require Net::MQTT::Simple; $Net::MQTT::Simple::KEEPALIVE_INTERVAL = 2; my $r = sub { LoxBerry::IO::mqtt_retain($_[0], "v") };'
		. '$r->("Perl/1"); sleep 5; $r->("Perl/2"); $r->("Perl/3"); sleep 1; $r->("Perl/4");',
	PHP => 'mqtt_retain("PHP/0", "v"); ' . $php_short . 'mqtt_retain("PHP/1", "v"); sleep(5); mqtt_retain("PHP/2", "v"); mqtt_retain("PHP/3", "v"); sleep(5);'
		. 'echo mqtt_get("PHP/2"); mqtt_retain("PHP/4", "v");',
	Python => 'io.mqtt_connect()._keepalive = 2; io.mqtt_retain("Python/1", "v"); time.sleep(5); io.mqtt_retain("Python/2", "v"); io.mqtt_retain("Python/3", "v")',
);
my ( $plain, $tls, $restart ) = ( broker('plain'), broker( 'tls', 1 ), broker('restart') );
my %script = map { my $b = $_; map { ( "$b->{dir} $_" => script( $b, $_, $pause{$_} ) ) } sort keys %pause } ( $plain, $tls );

# mqtt_connect returns the phpMQTT object, also when it is called again
# (the restart of the broker below forgets the value)
my $again = script( $restart, 'PHP', '$first = mqtt_connect(); $second = mqtt_connect(); echo get_class($second), $second === $first ? " same" : " other";'
	. '$second->publish("connect/2", "v", 0, true); $second->close();' );
is( finish($again), 0, 'PHP: second mqtt_connect, script ends without an error' ) or diag substr( read_file("$again->{out}.err"), 0, 1000 );
is( read_file( $again->{out} ), 'Bluerhinos\phpMQTT same', 'PHP: second mqtt_connect returns the same object' );
is( retained($restart), 'connect/2', 'PHP: second mqtt_connect, the value is retained' );

# Meanwhile: the broker restarts, then it is away for the next value and comes back
my $php = script( $restart, 'PHP', 'function step($n) { echo "$n\n"; while (!file_exists(getenv("LBHOMEDIR") . "/go$n")) { usleep(50000); clearstatcache(); } }'
	. 'mqtt_retain("r/1", "v"); step(1); mqtt_retain("r/2", "v"); step(2); $t = microtime(true); for ($i = 0; $i < 20; $i++) { $x = mqtt_retain("r/lost", "v"); }'
	. 'echo "away ", var_export($x, true), " ", round(microtime(true) - $t), "\n"; step(3); sleep(10); echo mqtt_retain("r/3", "v"), "\n";' );
wait_for( sub { read_file( $php->{out} ) =~ /^1$/m } );
stop($restart);
start($restart);
write_file( "$restart->{dir}/go1", '' );
wait_for( sub { read_file( $php->{out} ) =~ /^2$/m } );
sleep 0.3;
is( retained($restart), 'r/2', 'PHP: value after a restart of the broker' );
stop($restart);
write_file( "$restart->{dir}/go2", '' );
wait_for( sub { read_file( $php->{out} ) =~ /^3$/m } );
like( read_file( $php->{out} ), qr/^away NULL 0$/m, 'PHP: without a broker the script goes on without waiting and gets no topic back' );
start($restart);
write_file( "$restart->{dir}/go3", '' );
is( finish($php), 0, 'PHP: script ends without an error' );
is( retained($restart), 'r/3', 'PHP: values are sent again when the broker is back' );

for my $b ( $plain, $tls ) {
	my ($mode) = $b->{dir} =~ m{([^/]+)$};
	for my $lang ( sort keys %pause ) {
		my $s = $script{"$b->{dir} $lang"};
		is( finish($s), 0, "$lang, $mode: script ends without an error" ) or diag substr( read_file("$s->{out}.err"), 0, 1000 );
	}
	my $got = retained($b);
	is( join( ' ', $got =~ /(Perl\S+)/g ),   'Perl/1 Perl/2 Perl/3 Perl/4',    "Perl, $mode: all values after a pause" );
	is( join( ' ', $got =~ /(PHP\S+)/g ),    'PHP/0 PHP/1 PHP/2 PHP/3 PHP/4', "PHP, $mode: all values after a pause" );
	is( join( ' ', $got =~ /(Python\S+)/g ), 'Python/1 Python/2 Python/3',     "Python, $mode: all values after a pause" );
	is( read_file("$b->{dir}/PHP.out"), 'v', "PHP, $mode: mqtt_get after a pause" );
}

# The last value before the end of a Perl script. If the script has not read the answers of
# the broker, the kernel resets the connection, and the value can get lost on a busy system.
# This broker notes how the connection ends: "end" or "reset". It keeps its side open for
# topic "slow", so the script has to end by itself.
my $server = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1' ) or die $!;
my $last   = { dir => "$home/last" };
make_path( map { "$last->{dir}/$_" } qw(config/system data/system log/system_tmpfs) );
write_file( "$last->{dir}/config/system/general.json", encode_json( {
	Base => { Version => '4.0.0', Lang => 'en' }, Timeserver => { Timezone => 'Europe/Berlin' }, Miniserver => {},
	Mqtt => { Uselocalbroker => 'true', Brokerhost => 'localhost', Brokerport => $server->sockport . '', Brokeruser => 'u', Brokerpass => 'p', Udpinport => '11884', Tlsenabled => 'false' },
} ) );
my $first = 'LoxBerry::IO::mqtt_retain("first", "v"); sleep 1; ';
my %last = (
	'end of the script'  => $first . 'LoxBerry::IO::mqtt_retain("last", "v"); exit 3;',
	'die'                => $first . 'LoxBerry::IO::mqtt_retain("last", "v"); $! = 3; die "on purpose";',
	'object goes away'   => $first . 'LoxBerry::IO::mqtt_retain("last", "v"); undef $LoxBerry::IO::mqtt; require POSIX; POSIX::_exit(3);',
	'child process ends' => $first . 'if (!fork()) { exit 0 } wait; LoxBerry::IO::mqtt_retain("last", "v"); exit 3;',
	'slow broker'        => $first . 'LoxBerry::IO::mqtt_retain("slow/last", "v"); exit 3;',
);
for my $name ( sort keys %last ) {
	my $s = script( $last, 'Perl', $last{$name} );
	my ( $data, $end, $c ) = ( '', 'no connection' );
	eval {
		local $SIG{ALRM} = sub { die "timeout\n" };
		alarm 20;
		$c = $server->accept;
		sysread( $c, $data, 4096 );
		syswrite $c, "\x20\x02\0\0";
		my $n;
		1 while $n = sysread( $c, $data, 4096, length $data );
		$end = defined $n ? 'end' : 'reset';
		alarm 0;
		1;
	} or $end = $@;
	alarm 0;
	close $c if $c and $name ne 'slow broker';
	my $t      = time;
	my $status = finish($s) >> 8;
	is( "$end $status", 'end 3', "Perl, last value ($name): connection is closed without a reset, exit code is kept" ) or diag read_file("$s->{out}.err");
	like( $data, qr/lastv/, "Perl, last value ($name): complete" );
	unlike( $data, qr/\xe0\0\z/, "Perl, last value ($name): no DISCONNECT, the last will stays valid" );
	cmp_ok( time - $t, '<', 5, "Perl, last value ($name): script does not hang" ) if $name eq 'slow broker';
}

# The same with a real broker and TLS, and with a last will
my $will = 'my $m = LoxBerry::IO::mqtt_connect(); $m->last_will("last/will", "gone", 1); LoxBerry::IO::mqtt_retain("last/1", "v"); '
	. 'LoxBerry::IO::mqtt_get("last/1"); LoxBerry::IO::mqtt_retain("last/2", "v"); exit 3;';
for my $b ( broker('will'), broker( 'willtls', 1 ) ) {
	my ($mode) = $b->{dir} =~ m{([^/]+)$};
	my $s = script( $b, 'Perl', $will );
	is( finish($s) >> 8, 3, "Perl, $mode: exit code is kept" ) or diag read_file("$s->{out}.err");
	is( retained($b), 'last/1 last/2 last/will', "Perl, $mode: last value and last will arrive" );
	unlike( read_file("$b->{dir}/mosquitto.log"), qr/error/i, "Perl, $mode: no error in the log of the broker" );
}

done_testing();
