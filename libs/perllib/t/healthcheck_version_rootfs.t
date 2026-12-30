#!/usr/bin/env perl
# check_lbversion and check_readonlyrootfs in healthcheck.pl
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $dir;

BEGIN {
	# Config of this test goes to a disposable LoxBerry folder
	$dir = tempdir( CLEANUP => 1 );
	make_path("$dir/config/system");
	$ENV{LBHOMEDIR} = $dir;
}
use lib "$FindBin::Bin/..";
use LoxBerry::System;
use JSON;
use HTTP::Response;
use LWP::UserAgent;

is( $lbhomedir, $dir, 'test uses its own LoxBerry folder' ) or BAIL_OUT('would read the real config');

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die $!;
	print $fh $content;
	close $fh;
}

# healthcheck.pl starts working when it is loaded, so take only the functions
my $source = do {
	open( my $fh, '<', "$FindBin::Bin/../../../sbin/healthcheck.pl" ) or die $!;
	local $/;
	<$fh>;
};
sub load {
	my ( $name, $from, $to ) = @_;
	my ($function) = $source =~ /^(sub $name\s*\{.*?^\})/ms;
	$function =~ s/\Q$from\E/$to/g if defined $from;
	no strict;
	no warnings;
	eval "$function; 1" or die $@;
}
load('check_lbversion');

# GitHub answers with this list
my $releases;
{
	no warnings 'redefine';
	*LWP::UserAgent::request = sub {
		return HTTP::Response->new(500) if !$releases;
		return HTTP::Response->new( 200, 'OK', [ 'Content-Type' => 'application/json' ], encode_json($releases) );
	};
}

sub lbversion {
	my ( $current, @list ) = @_;
	put( "$dir/config/system/general.json", encode_json( { Base => { Version => $current }, Update => {} } ) );
	# A leading p marks a pre-release
	$releases = @list ? [ map { { tag_name => s/^p//r, prerelease => /^p/ ? JSON::true : JSON::false } } @list ] : undef;
	return check_lbversion('check');
}

# Release list of December 2026, newest first
my @list = qw(4.0.1.7.1 p4.0.1.7 p4.0.1.6 4.0.1.5 p4.0.1.1 4.0.0.15 4.0.0.13 3.0.1.3);

my $r = lbversion( '4.0.0.15', @list );
is( $r->{status}, 4, 'two newer releases: warning' );
like( $r->{result}, qr/available: v?4\.0\.1\.7\.1$/, 'the newest one is named' );
$r = lbversion( '4.0.0.15', reverse @list );
like( $r->{result}, qr/available: v?4\.0\.1\.7\.1$/, 'also with another order' );
$r = lbversion( '4.0.0.15', 'nightly', '4.0.0.9', '4.0.0.100', '4.0.0.20' );
like( $r->{result}, qr/available: v?4\.0\.0\.100$/, 'compared as version, not as text' );
$r = lbversion( '4.0.1.5', @list );
like( $r->{result}, qr/available: v?4\.0\.1\.7\.1$/, 'one newer release' );
$r = lbversion( '4.0.1.7.1', 'p5.0.0', @list );
is( $r->{status}, 5, 'up to date, a newer pre-release does not count' );
$r = lbversion('4.0.1.5');
is( $r->{status}, 4, 'GitHub does not answer' );
like( $r->{result}, qr/Could not get/, 'and the message says so' );

# The root filesystem
my $mounts = "$dir/mounts";
load( 'check_readonlyrootfs', '/proc/mounts', $mounts );

sub rootfs {
	put( $mounts, join '', map { "$_ 0 0\n" } @_ );
	return check_readonlyrootfs('check')->{status};
}

my @other = ( 'proc /proc proc rw,nosuid', '/dev/mmcblk0p1 /boot/firmware vfat rw,relatime' );
is( rootfs( '/dev/mmcblk0p2 / ext4 rw,noatime', @other ), 5, 'ext4 rw' );
is( rootfs( '/dev/mmcblk0p2 / ext4 ro,noatime,errors=remount-ro', @other ), 3, 'ext4 ro' );
is( rootfs( '/dev/sda2 / btrfs rw,relatime,subvol=/@', @other ), 5, 'btrfs rw' );
is( rootfs( '/dev/sda2 / btrfs ro,relatime,subvol=/@', @other ), 3, 'btrfs ro' );
is( rootfs( 'rpool/data/subvol-100-disk-0 / zfs rw,xattr,posixacl', @other ), 5, 'zfs rw (container)' );
is( rootfs( 'overlay / overlay ro,lowerdir=/rw,upperdir=/b', @other ), 3, 'overlay ro' );
is( rootfs( 'rootfs / rootfs rw', '/dev/root / ext4 ro,noatime', @other ), 3, 'the last mount of / counts' );
is( rootfs(@other), 3, 'no entry for /' );
unlink $mounts;
is( check_readonlyrootfs('check')->{status}, 3, 'mount list not readable' );

# And once with the real mounts of this system
load('check_readonlyrootfs');
# (access also notices a read-only filesystem, -w alone only looks at the permissions)
my $real = do { use filetest 'access'; -w '/' } ? 5 : 3;
SKIP: {
	skip 'needs root', 1 if $> != 0;
	is( check_readonlyrootfs('check')->{status}, $real, 'real mounts of this system' );
}

done_testing();
