#!/usr/bin/env perl
# Plugin uninstall page: only the checksum of an installed plugin starts the
# installer, the parameter never reaches a shell.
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
my $md5 = 'a' x 32;
my $sudolog = "$home/sudo.log";
my $canary = "$home/canary";

make_path(map { "$home/$_" } 'config/system', 'data/system/tmp/uploads', 'log/system_tmpfs', 'fakebin');
symlink("$root/$_", "$home/$_") or die $! for 'templates', 'libs', 'webfrontend';

sub spew { my ($file, $content) = @_; open(my $fh, '>', $file) or die "$file: $!"; print $fh $content; close $fh; }
sub slurp { my ($file) = @_; open(my $fh, '<', $file) or return ''; local $/; return <$fh> // ''; }

spew("$home/config/system/general.json", slurp("$root/config/system/general.json.default"));
spew("$home/config/system/lockfiles.default", "plugininstall\n");
spew("$home/config/system/general.cfg", "[BASE]\nLANG=en\nVERSION=4.0.0.0\n");
my $plugindb = qq({"plugins":{"$md5":{"md5":"$md5","name":"test","folder":"test","title":"Test","version":"1.0",)
	. qq("author_name":"a","author_email":"a\@b.c","interface":"2.0"}}});
spew("$home/data/system/plugindatabase.json$_", $plugindb) for '', '-';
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

like(get('plugininstall.cgi', do => 'uninstall', pid => $md5), qr/<b>Test<\/b>\?/, 'the question names the plugin');
is(slurp($sudolog), '', 'nothing is started before the answer');

my $page = get('plugininstall.cgi', do => 'uninstall', pid => $md5, answer => 1);
is(slurp($sudolog), "$home/sbin/plugininstall.pl action=uninstall pid=$md5\n", 'an installed plugin is uninstalled');
unlike($page, qr/installer output/, 'installer output does not end up in the page');

for my $pid ("$md5; touch $canary", "\$(touch $canary)", "$md5\n", 'b' x 32, '') {
	$page = get('plugininstall.cgi', do => 'uninstall', pid => $pid, answer => 1);
	(my $name = $pid) =~ s/\Q$home\E|\n//g;
	is(slurp($sudolog), '', "pid '$name': installer is not started");
	ok(!-e $canary, "pid '$name': nothing is executed");
	# The plugin page or, if apt runs on the test machine, its "please wait"
	ok($page =~ /name="uploadfile"|another Update or Plugin/, "pid '$name': back to the plugin page");
}

done_testing();
