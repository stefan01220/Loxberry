#!/usr/bin/env perl
# sbin/installautofs.sh installs the autofs map of the network shares into
# /etc. Runs against a throwaway etc folder.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(abs_path);
use File::Temp qw(tempdir);
use File::Path qw(make_path);

plan skip_all => 'needs Linux' unless $^O eq 'linux';

my $root = abs_path("$FindBin::Bin/../../..");
my $script = "$root/sbin/installautofs.sh";
my $release = "$root/system/autofs/auto.smb";
my $entry_line = "/media/smb /etc/auto.loxberry_smb --timeout=300 --ghost\n";

sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; return <$fh> // '' }
sub spew { my ($f, $c) = @_; open(my $fh, '>', $f) or die "$f: $!"; print $fh $c; close $fh }

sub setup {
	my $dir = tempdir(CLEANUP => 1);
	make_path("$dir/etc/auto.master.d", "$dir/home/system/autofs");
	spew("$dir/home/system/autofs/auto.smb", slurp($release));
	spew("$dir/home/system/autofs/loxberry_smb.autofs", "/media/smb $dir/home/system/autofs/auto.smb --timeout=300 --ghost\n");
	return ($dir, "$dir/etc", "$dir/home/system/autofs");
}

sub run { system("sh -c 'exec bash \"$script\" \"$release\" \"$_[0]\"' >/dev/null 2>&1") == 0 }

sub is_own_copy {
	my ($file, $mode, $name) = @_;
	ok(-f $file && !-l $file, "$name is a file, not a link");
	is((stat $file)[2] // 0, 0100000 | $mode, "$name has mode " . sprintf('%o', $mode));
	is((stat $file)[4], 0, "$name belongs to root") if ($> == 0);
}

{
	# installed by the current installer
	my ($dir, $etc, $autofs) = setup();
	symlink("$autofs/loxberry_smb.autofs", "$etc/auto.master.d/loxberry_smb.autofs") or die $!;
	spew("$etc/auto.smb", "# from Debian\n");
	ok(run($etc), 'installer layout: script succeeds');
	is_own_copy("$etc/auto.loxberry_smb", 0755, 'map');
	is(slurp("$etc/auto.loxberry_smb"), slurp($release), 'map has the content of the release');
	is_own_copy("$etc/auto.master.d/loxberry_smb.autofs", 0644, 'map entry');
	is(slurp("$etc/auto.master.d/loxberry_smb.autofs"), $entry_line, 'map entry names the map in /etc');
	is(slurp("$etc/auto.smb"), "# from Debian\n", 'a foreign auto.smb is left alone');
	like(slurp("$autofs/loxberry_smb.autofs"), qr{home/system/autofs}, 'the file in the home directory is not written');
	ok(run($etc), 'a second run succeeds');
}

{
	# upgraded from an old version: line in auto.master, auto.smb linked
	my ($dir, $etc, $autofs) = setup();
	spew("$etc/auto.master", "/media/smb /etc/auto.smb --timeout=300 --ghost\n");
	symlink("$autofs/auto.smb", "$etc/auto.smb") or die $!;
	ok(run($etc), 'old layout: script succeeds');
	is(readlink("$etc/auto.smb"), 'auto.loxberry_smb', 'auto.smb points to the copy in /etc');
	ok(!-e "$etc/auto.master.d/loxberry_smb.autofs", 'no second map entry');
	spew("$autofs/auto.smb", "#!/bin/sh\necho changed\n");
	is(slurp("$etc/auto.smb"), slurp($release), 'changes in the home directory have no effect');
}

{
	# new installation
	my ($dir, $etc) = setup();
	ok(run($etc), 'new installation: script succeeds');
	is(slurp("$etc/auto.master.d/loxberry_smb.autofs"), $entry_line, 'map entry is created');
}

sub output { return scalar `sh -c 'exec bash "$script" "$release" "$_[0]"' 2>&1` }

{
	# line written by hand: cannot be changed, but is reported
	my ($dir, $etc, $autofs) = setup();
	my $line = "/media/smb $dir/home/system/autofs/auto.smb --timeout=300 --ghost\n";
	spew("$etc/auto.master", $line);
	like(output($etc), qr/^WARNING: /m, 'a line with the map of the LoxBerry folder is reported');
	is(slurp("$etc/auto.master"), $line, 'auto.master is not changed');
	spew("$etc/auto.master", "#$line");
	unlike(output($etc), qr/WARNING/, 'a comment is not reported');
}

ok(!run('/nonexistent/etc'), 'a failure is reported');

like(slurp("$root/sbin/loxberryupdate/update_v4.0.1.8.pl"), qr/installautofs\.sh/, 'the update script calls it');

done_testing();
