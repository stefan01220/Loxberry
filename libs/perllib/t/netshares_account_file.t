#!/usr/bin/env perl
# Network shares page: the file with the account data of a server gets one line
# per setting and is private. The real CGI runs in a throwaway LBHOMEDIR with
# invented values. Only size and mode of the written file are looked at.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use URI::Escape qw(uri_escape);

plan skip_all => 'needs Linux' unless $^O eq 'linux';

my $root = abs_path("$FindBin::Bin/../../..");
my $home = tempdir(CLEANUP => 1);
# Folder name as used by netshares.cgi
my $accounts = "$home/system/samba/credentials";

make_path(map { "$home/$_" } 'config/system', 'data/system', 'log/system_tmpfs', 'fakebin', 'system/storage/smb');
make_path($accounts);
symlink("$root/$_", "$home/$_") or die $! for 'templates', 'libs', 'webfrontend';

sub spew { my ($file, $content) = @_; open(my $fh, '>', $file) or die "$file: $!"; print $fh $content; close $fh; }

open(my $default, '<', "$root/config/system/general.json.default") or die $!;
spew("$home/config/system/general.json", do { local $/; <$default> });
spew("$home/config/system/general.cfg", "[BASE]\nLANG=en\nVERSION=4.0.0.0\n");
spew("$home/fakebin/sudo", "#!/bin/sh\nexit 0\n");
chmod 0755, "$home/fakebin/sudo";

sub save {
	my (%param) = @_;
	%param = (saveformdata => 1, type => 'smb', serverip => 'nas', %param);
	local %ENV = (%ENV, LBHOMEDIR => $home, PERL5LIB => "$root/libs/perllib", PATH => "$home/fakebin:$ENV{PATH}",
		REQUEST_METHOD => 'GET', REQUEST_URI => '/admin/system/netshares.cgi', SCRIPT_NAME => '/admin/system/netshares.cgi',
		QUERY_STRING => join('&', map { "$_=" . uri_escape($param{$_}) } sort keys %param));
	system("$^X '$root/webfrontend/htmlauth/system/netshares.cgi' >/dev/null 2>&1");
}

# Size of the file with these two values on one line each
sub expected { my ($user, $pass) = @_; return length("uid=1001\ngid=1001\nusername=$user\npassword=$pass\n") }

umask 0022;
save(username => 'user', password => 'invented pass word');
is(-s "$accounts/nas", expected('user', 'invented pass word'), 'normal values are written unchanged');
is((stat "$accounts/nas")[2] & 0777, 0600, 'the file is private');

save(username => "user\nvers=1.0", password => "pw\r\ndomain=x\n");
is(-s "$accounts/nas", expected('uservers=1.0', 'pwdomain=x'), 'line breaks do not add lines');

# An existing file with wider rights is tightened when saved again
chmod 0644, "$accounts/nas";
save(username => 'user', password => 'pw');
is((stat "$accounts/nas")[2] & 0777, 0600, 'existing file becomes private');

done_testing();
