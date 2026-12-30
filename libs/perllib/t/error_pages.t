#!/usr/bin/env perl
# Apache error pages: the requested address is shown as text, never as HTML
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Spec;

my $dir = File::Spec->catdir($FindBin::Bin, ('..') x 3, 'webfrontend', 'html', 'system', 'error');
plan skip_all => 'php not available' if system('php -v >/dev/null 2>&1') != 0;

sub page {
	my ($lang, $url) = @_;
	my $code = '$_SERVER["REDIRECT_STATUS"] = "404"; $_SERVER["REDIRECT_URL"] = $argv[1]; include $argv[2];';
	open(my $php, '-|', 'php', '-r', $code, '--', $url, "$dir/$lang.php") or die $!;
	local $/;
	return <$php>;
}

for my $lang ('de', 'en') {
	my $html = page($lang, q{/a<b class="x">'&});
	unlike($html, qr/<b class/, "$lang: markup in the address is not interpreted");
	like($html, qr{/a&lt;b class=&quot;x&quot;&gt;&#0?39;&amp;}, "$lang: address is shown as text");
	like(page($lang, "/plugins/pr\xc3\xbcfung/index.cgi"), qr{ /plugins/pr\xc3\xbcfung/index\.cgi },
		"$lang: a normal address is shown unchanged");
	like(page($lang, "/a\xff"), qr{ /a\S+ }, "$lang: invalid UTF-8 does not blank the address");
}

done_testing();
