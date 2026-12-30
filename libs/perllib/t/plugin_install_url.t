#!/usr/bin/env perl
# Plugin page: the address from the AppStore link (parameter url) is filled in
# as text. The real CGI runs in a throwaway LBHOMEDIR.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use URI::Escape qw(uri_escape);
use HTML::Entities qw(decode_entities);

my $root = abs_path("$FindBin::Bin/../../..");
my $home = tempdir(CLEANUP => 1);

make_path(map { "$home/$_" } 'config/system', 'data/system/tmp/uploads', 'log/system_tmpfs');
symlink("$root/$_", "$home/$_") or die $! for 'templates', 'libs', 'webfrontend';

sub spew { my ($file, $content) = @_; open(my $fh, '>', $file) or die "$file: $!"; print $fh $content; close $fh; }
sub slurp { my ($file) = @_; open(my $fh, '<', $file) or return ''; local $/; return <$fh> // ''; }

spew("$home/config/system/general.json", slurp("$root/config/system/general.json.default"));
spew("$home/config/system/lockfiles.default", "plugininstall\n");
spew("$home/config/system/general.cfg", "[BASE]\nLANG=en\nVERSION=4.0.0.0\n");
spew("$home/data/system/plugindatabase.json$_", '{"plugins":{}}') for '', '-';

for my $url ('https://example.org/plugin-1.0.zip?a=1&b=2', 'https://example.org/"><u class="x">.zip', "https://example.org/a'b.zip") {
	local %ENV = (%ENV, LBHOMEDIR => $home, PERL5LIB => "$root/libs/perllib", REQUEST_METHOD => 'GET',
		REQUEST_URI => '/admin/system/plugininstall.cgi', SCRIPT_NAME => '/admin/system/plugininstall.cgi',
		QUERY_STRING => 'url=' . uri_escape($url));
	open(my $fh, '-|', "$^X '$root/webfrontend/htmlauth/system/plugininstall.cgi' 2>/dev/null") or die $!;
	my $page = do { local $/; <$fh> // '' };
	close $fh;
	SKIP: {
		# If apt runs on the test machine, the page asks to wait
		skip 'page is locked by a running installation', 2 if $page =~ /another Update or Plugin/;
		my ($value) = $page =~ /id="archiveurl".*? placeholder="[^"]*" value="([^"]*)"/s;
		is(decode_entities($value // ''), $url, "$url is filled in unchanged");
		unlike($page, qr/<u class="x">/, "$url is not shown as HTML");
	}
}

done_testing();
