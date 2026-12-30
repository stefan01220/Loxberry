#!/usr/bin/env perl
# Network shares page: server and type must not reach a shell or leave their
# folder.
# The real CGI runs in a throwaway LBHOMEDIR with a stand-in for sudo.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use URI::Escape qw(uri_escape);

my $root = abs_path("$FindBin::Bin/../../..");
my $home = tempdir(CLEANUP => 1);
my $sudolog = "$home/sudo.log";
my $canary = "$home/canary";

make_path(map { "$home/$_" } 'config/system', 'data/system', 'log/system_tmpfs', 'fakebin',
	'system/storage/smb', 'system/storage/nfs');
symlink("$root/$_", "$home/$_") or die $! for 'templates', 'libs', 'webfrontend';

sub spew { my ($file, $content) = @_; open(my $fh, '>', $file) or die "$file: $!"; print $fh $content; close $fh; }
sub slurp { my ($file) = @_; open(my $fh, '<', $file) or return ''; local $/; return <$fh> // ''; }

spew("$home/config/system/general.json", slurp("$root/config/system/general.json.default"));
spew("$home/config/system/general.cfg", "[BASE]\nLANG=en\nVERSION=4.0.0.0\n");
spew("$home/fakebin/sudo", "#!/bin/sh\nprintf '%s\\n' \"\$*\" >> '$sudolog'\necho installer output\n");
chmod 0755, "$home/fakebin/sudo";

# GET request to a CGI, returns the page
sub get {
	my ($cgi, %param) = @_;
	unlink $sudolog, $canary;
	local %ENV = (%ENV, LBHOMEDIR => $home, PERL5LIB => "$root/libs/perllib", PATH => "$home/fakebin:$ENV{PATH}",
		REQUEST_METHOD => 'GET', REQUEST_URI => "/admin/system/$cgi", SCRIPT_NAME => "/admin/system/$cgi",
		QUERY_STRING => join('&', map { "$_=" . uri_escape($param{$_}) } sort keys %param));
	open(my $page, '-|', "$^X '$root/webfrontend/htmlauth/system/$cgi' 2>'$home/stderr.log'") or die $!;
	local $/;
	return <$page> // '';
}

my $storage = "$home/system/storage";
for my $server ('192.168.1.5', 'my-nas.fritz.box', 'NAS_1', 'fe80::1', '::1', 'müller-nas', 'fe80::1%eth0') {
	get('netshares.cgi', saveformdata => 1, type => 'smb', serverip => $server eq 'NAS_1' ? " $server " : $server, username => 'u', password => 'p');
	is(readlink("$storage/smb/$server"), "/media/smb/$server", "server $server is added");
	like(get('netshares.cgi', a => 'del', server => "$server|smb"), qr/a=del&s=\Q@{[ $server =~ s{%}{%25}r ]}\E&t=smb&q=y/, 'question before removing');
	ok(-l "$storage/smb/$server", 'the question does not remove anything');
	get('netshares.cgi', a => 'del', q => 'y', s => $server, t => 'smb');
	ok(!-l "$storage/smb/$server", "server $server is removed");
}

for my $bad ("x; touch $canary", "\$(touch $canary)", '../x', '..', '-f', 'a b', "a\nb", '') {
	(my $name = $bad) =~ s/\Q$home\E|\n//g;
	for my $request (
		{ saveformdata => 1, type => 'smb', serverip => $bad },
		{ saveformdata => 1, type => $bad, serverip => 'nas' },
		{ a => 'del', q => 'y', s => $bad, t => 'smb' },
		{ a => 'del', q => 'y', s => 'nas', t => $bad },
	) {
		# As a type this is an ordinary folder name
		next if ($request->{type} // $request->{t}) eq '-f';
		my $page = get('netshares.cgi', %$request);
		like($page, qr/IP address or hostname is invalid/, "'$name' is rejected");
		ok(!-e $canary, "'$name': nothing is executed");
		is(slurp($sudolog), '', "'$name': autofs is not restarted");
	}
}
unlike(get('netshares.cgi', a => 'del', server => '<b class="x">|smb'), qr/<b class="x">/, 'server name is not shown as HTML');

# Entries saved by an older version keep working: shown as text, saved again
# and removed, without a shell
for my $old ('my nas', "o'nas", "x;touch canary2", '$(id)', '\\\\nas', 'a|b', '<b>', '-x') {
	next if $old =~ m{/};
	symlink("/media/smb/$old", "$storage/smb/$old") or die "$old: $!";
	my $page = get('netshares.cgi', a => 'del', server => "$old|smb");
	like($page, qr/q=y/, "old entry '$old': question before removing");
	my ($url) = $page =~ /a=del&s=([^&]*)&t=smb&q=y/;
	$url =~ s/%([0-9A-F]{2})/chr(hex($1))/ge;
	is($url, $old, "old entry '$old': link carries the name");
	get('netshares.cgi', saveformdata => 1, type => 'smb', serverip => $old, username => 'u', password => 'p2');
	like(slurp($sudolog), qr/autofs/, "old entry '$old' can be saved again");
	ok(!-e "canary2", "old entry '$old': nothing is executed");
	get('netshares.cgi', a => 'del', q => 'y', s => $old, t => 'smb');
	ok(!-l "$storage/smb/$old", "old entry '$old' is removed");
}
symlink("/media/smb/<b>", "$storage/smb/<b class=\"x\">") or die $!;
unlike(get('netshares.cgi', a => 'del', server => '<b class="x">|smb'), qr/<b class="x">/, 'old entry is not shown as HTML');
unlink("$storage/smb/<b class=\"x\">");

spew("$storage/keep", '');
get('netshares.cgi', a => 'del', q => 'y', s => '../keep', t => 'smb');
ok(-e "$storage/keep", 'files outside the folder are not removed');

done_testing();
