#!/usr/bin/env perl
# Plugin archives and release.cfg are installed as root: a server with an
# untrusted certificate must not be accepted, and https must not fall back to
# http. Uses its own HTTPS server on 127.0.0.1 with a throwaway certificate.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(abs_path);
use File::Spec;
use File::Temp qw(tempdir);
use IO::Socket::INET;
use lib File::Spec->catdir($FindBin::Bin, '..');
use LoxBerry::PluginDownload qw(download_plugin_archive);
use LoxBerry::AppStore;

my $root = abs_path("$FindBin::Bin/../../..");
my $dir = tempdir(CLEANUP => 1);
chomp(my $curl = `which curl 2>/dev/null`);
plan skip_all => 'curl or IO::Socket::SSL not available' if !$curl || !eval { require IO::Socket::SSL; 1 };
plan skip_all => 'openssl not available' if system("openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost"
	. " -addext subjectAltName=DNS:localhost,IP:127.0.0.1 -keyout $dir/server.key -out $dir/server.crt >/dev/null 2>&1") != 0;

my $http = IO::Socket::INET->new(Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0) or die $!;
my $https = IO::Socket::SSL->new(Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0,
	SSL_cert_file => "$dir/server.crt", SSL_key_file => "$dir/server.key") or die "HTTPS server: $!";
my %url = (http => 'http://127.0.0.1:' . $http->sockport, https => 'https://127.0.0.1:' . $https->sockport);

my @servers;
for my $listen ($http, $https) {
	my $pid = fork();
	die $! if !defined $pid;
	push @servers, $pid and next if $pid;
	while (1) {
		my $client = $listen->accept or next;    # failed TLS handshakes end here
		my $request = <$client> // '';
		while (my $line = <$client>) { last if $line =~ /^\r?\n$/; }
		my $body = '{"plugins":[{"name":"from server"}]}';
		print $client $request =~ m{ /to-http }
			? "HTTP/1.0 302 Found\r\nLocation: $url{http}/file\r\n\r\n"
			: "HTTP/1.0 200 OK\r\nContent-Length: " . length($body) . "\r\n\r\n$body";
		close $client;
	}
}
END { local $?; kill 'TERM', @servers if @servers; waitpid($_, 0) for @servers; }

my $file = "$dir/archive.zip";
my ($ok, $error) = download_plugin_archive($curl, "$url{https}/file", $file);
ok(!$ok, 'untrusted certificate: archive is refused');
like($error, qr/code 60\b/, 'the message names the certificate');
ok(!-e $file, 'no archive is left for the installer');

my (undef, $source) = LoxBerry::AppStore::load_catalog("$url{https}/file", "$dir/cache.json", 0, '4.0');
isnt($source, 'live', 'untrusted certificate: AppStore catalog is refused');

{
	local $ENV{CURL_CA_BUNDLE} = "$dir/server.crt";
	($ok, $error) = download_plugin_archive($curl, "$url{https}/file", $file);
	ok($ok, 'trusted certificate: archive is loaded') or diag $error;
	(undef, $source) = LoxBerry::AppStore::load_catalog("$url{https}/file", "$dir/cache.json", 0, '4.0');
	is($source, 'live', 'trusted certificate: AppStore catalog is loaded');
	unlink $file;
	($ok, $error) = download_plugin_archive($curl, "$url{https}/to-http", $file);
	ok(!$ok, 'https is not redirected to http');
	like($error, qr/redirected to http\b/, 'the message names the redirect');
	(undef, $source) = LoxBerry::AppStore::load_catalog("$url{https}/to-http", "$dir/cache2.json", 0, '4.0');
	isnt($source, 'live', 'https is not redirected to http: AppStore catalog');
	(undef, $source) = LoxBerry::AppStore::load_catalog("$url{http}/file", "$dir/cache2.json", 0, '4.0');
	is($source, 'live', 'plain http catalog still works');
}
($ok, $error) = download_plugin_archive($curl, "$url{http}/file", $file);
ok($ok, 'plain http URLs of existing plugins still work') or diag $error;

my $options = LoxBerry::PluginDownload->can('curl_tls_options') || sub { 'missing' };
is_deeply([$options->('https://example.invalid/a')], ['--proto-redir', '=https'], 'options for https');
is_deeply([$options->('http://example.invalid/a')], [], 'options for http');

# No caller switches the verification off on its own
for my $source ('sbin/pluginsupdate.pl', 'libs/perllib/LoxBerry/PluginDownload.pm', 'libs/perllib/LoxBerry/AppStore.pm') {
	open(my $fh, '<', "$root/$source") or die $!;
	my @insecure = grep { /curl/i && /\s'?-(?:-insecure|[a-zA-Z]*k[a-zA-Z]*)\b/ } <$fh>;
	is("@insecure", '', "$source: certificates are always verified");
}

done_testing();
