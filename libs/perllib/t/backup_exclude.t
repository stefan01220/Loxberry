#!/usr/bin/env perl
# Folders left out of the backup: exclude_dirs, mount_of, exclude_pattern and
# dir_size in clone_sd.pl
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
	make_path("$dir/opt/loxberry/config/system");
	$ENV{LBHOMEDIR} = "$dir/opt/loxberry";
}
use lib "$FindBin::Bin/..";
use LoxBerry::System;
use Cwd;

# clone_sd.pl starts working when it is loaded, so take only the functions
my $source = do {
	open( my $fh, '<', "$FindBin::Bin/../../../sbin/clone_sd.pl" ) or die $!;
	local $/;
	<$fh>;
};
my ( @warn, @info );
sub LOGWARN { push @warn, @_ }
sub LOGINF  { push @info, @_ }
foreach my $name (qw(exclude_dirs mount_of exclude_pattern dir_size)) {
	my ($function) = $source =~ /^(sub $name\s*\{.*?^\})/ms;
	eval "$function; 1" or die $@;
}

plan skip_all => 'temporary folder is on another drive than /' if ( ( stat($dir) )[0] != ( stat('/') )[0] );
$dir = Cwd::realpath($dir);

sub put {
	my ( $file, $size ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh 'x' x $size;
	close $fh;
}
make_path( map { "$dir/$_" } 'mnt/dietpi-backup/data', 'mnt/dietpi-backup2', 'mnt/dietpi_userdata', 'mnt/a [1]*', 'mnt/a 1x', 'sub/mnt/dietpi-backup' );
put( "$dir/mnt/dietpi-backup/data/big", 3_000_000 );
put( "$dir/mnt/dietpi-backup/.hidden", 10 );
put( "$dir/$_/keep", 10 ) foreach ( 'mnt/dietpi-backup2', 'mnt/dietpi_userdata', 'mnt/a [1]*', 'mnt/a 1x', 'sub/mnt/dietpi-backup' );
symlink( "$dir/mnt/dietpi-backup", "$dir/link" );

is_deeply( [ exclude_dirs("$dir/mnt/dietpi-backup/") ], ["$dir/mnt/dietpi-backup"], 'folder with a slash at the end' );
is_deeply( [ exclude_dirs("$dir/link") ], ["$dir/mnt/dietpi-backup"], 'a link gives the real folder' );
is_deeply( [ exclude_dirs( "$dir/mnt/dietpi-backup/data", "$dir/mnt/dietpi-backup2", "$dir/mnt/dietpi-backup", "$dir/mnt/dietpi-backup" ) ],
	[ "$dir/mnt/dietpi-backup", "$dir/mnt/dietpi-backup2" ], 'nothing is counted twice' );
is( scalar(@warn), 0, 'no warnings so far' );
is_deeply( [ exclude_dirs( "$dir/missing", undef, '', {} ) ], [], 'missing folder and empty entries' );
is( scalar(@warn), 0, 'a missing folder is no warning' );
# LoxBerry::JSON gives the bytes of the file as a string with the UTF-8 flag
my $umlaut = "$dir/mnt/M\xc3\xbcll";
make_path($umlaut);
my $fromjson = $umlaut;
utf8::upgrade($fromjson);
is_deeply( [ exclude_dirs($fromjson) ], [$umlaut], 'umlaut in the name' );
# /bin, /lib and so on are links into /usr on most systems
symlink( '/usr/lib', "$dir/liblink" );
symlink( $lbhomedir, "$dir/lblink" );
my @system = grep { -d } qw(/bin /sbin /lib /lib64 /usr/bin /usr/sbin /usr/lib /usr/share /etc/apt /usr/lib/apt /lib/apt);
foreach my $bad ( '/', '/etc', '/usr/', '/var/lib', '/mnt/..', 'mnt/x', "/mnt\n/x", $lbhomedir, "$dir/opt", "$dir/liblink", "$dir/lblink", @system ) {
	@warn = ();
	is_deeply( [ exclude_dirs($bad) ], [], "refused: " . $bad =~ s/\n/\\n/r );
	is( scalar(@warn), 1, ' ... with a warning' );
}
is_deeply( [ exclude_dirs('/proc') ], [], 'folder on another drive' );
is( mount_of('/proc'), '/proc', ' ... with its mount point' );
{
	# LoxBerry folder that is a link itself
	local $lbhomedir = "$dir/lblink";
	@warn = ();
	is_deeply( [ exclude_dirs("$dir/opt/loxberry") ], [], 'refused: target of the LoxBerry folder' );
	is( scalar(@warn), 1, ' ... with a warning' );
}
{
	# Folder mounted with "bind": same drive, but another mount point
	no warnings 'redefine';
	local *mount_of = sub { "$dir/mnt" };
	is_deeply( [ exclude_dirs("$dir/mnt/dietpi-backup") ], [], 'folder in a bind mount' );
}

cmp_ok( dir_size("$dir/mnt/dietpi-backup"), '>=', 3_000_000, 'size of a folder' );
cmp_ok( dir_size("$dir/mnt/dietpi-backup"), '<', 3_200_000, ' ... in bytes' );
is( dir_size("$dir/missing"), 0, 'size of a missing folder' );

# Real tar, with the options of clone_sd.pl
my ($options) = $source =~ m{cd /media/src2 && tar cSp (.*?) --exclude-from=};
ok( $options, 'tar options found' );
my $list = File::Temp->new();
print $list exclude_pattern($_) . "\n" foreach ( '/mnt/dietpi-backup', '/mnt/a [1]*' );
close $list;
my %files = map { chomp; s{^\./}{}; s{/$}{}; $_ => 1 } qx{cd '$dir' && tar c $options --exclude-from='$list' -f - . | tar t};
is( $?, 0, 'tar works' );
ok( $files{'mnt/dietpi-backup'}, 'the folder itself is in the backup' );
ok( !( grep { m{^mnt/dietpi-backup/} } keys %files ), ' ... but not its content' );
ok( $files{$_}, "still in the backup: $_" ) foreach ( 'mnt/dietpi-backup2/keep', 'mnt/dietpi_userdata/keep', 'sub/mnt/dietpi-backup/keep', 'mnt/a 1x/keep' );
ok( $files{'mnt/a [1]*'} && !$files{'mnt/a [1]*/keep'}, 'special characters in the name' );

done_testing();
