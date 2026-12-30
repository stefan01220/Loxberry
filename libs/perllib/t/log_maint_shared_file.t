#!/usr/bin/env perl
# logdb_cleanup of log_maint.pl: several log sessions can use the same logfile
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $dir;

BEGIN {
	# All logfiles and the log database go to a disposable LoxBerry folder
	$dir = tempdir( CLEANUP => 1 );
	make_path( "$dir/log/system_tmpfs", "$dir/log/plugins/demo", "$dir/config/system", "$dir/data/system" );
	$ENV{LBHOMEDIR} = $dir;
}
use lib "$FindBin::Bin/..";
use LoxBerry::System;
use LoxBerry::Log;
use Time::Piece;

is( $lbhomedir, $dir, 'test uses its own LoxBerry folder' ) or BAIL_OUT('would touch the real logs');

# log_maint.pl starts working when it is loaded, so take only the function
open( my $src, '<', "$FindBin::Bin/../../../sbin/log_maint.pl" ) or die $!;
my $source = do { local $/; <$src> };
close $src;
my ($function) = $source =~ /^(sub logdb_cleanup\s*\{.*?^\})/ms;
ok( $function, 'logdb_cleanup found' ) or BAIL_OUT('logdb_cleanup not found');
{
	no strict;
	no warnings;
	eval "$function; 1" or die $@;
}

my $mainlog = LoxBerry::Log->new( package => 'core', name => 'test', nofile => 1, loglevel => 7 );
my $dbh = LoxBerry::Log::log_db_init_database();

sub put {
	my ( $name, $content ) = @_;
	open( my $fh, '>', "$dir/log/plugins/demo/$name" ) or die $!;
	print $fh $content;
	close $fh;
	return "$dir/log/plugins/demo/$name";
}

sub content {
	my ($file) = @_;
	open( my $fh, '<', $file ) or return undef;
	local $/;
	return <$fh>;
}

# One finished session, $age days ago
sub session {
	my ( $name, $file, $age, $package ) = @_;
	my $when = localtime( time - $age * 86400 )->strftime('%Y-%m-%d %H:%M:%S');
	$dbh->do( 'INSERT INTO logs (PACKAGE, NAME, FILENAME, LOGSTART, LOGEND, LASTMODIFIED) VALUES (?,?,?,?,?,?)',
		undef, $package // 'demo', $name, $file, $when, $when, $when );
}

sub sessions {
	my ($name) = @_;
	return ( $dbh->selectrow_array( 'SELECT COUNT(*) FROM logs WHERE NAME = ?', undef, $name ) )[0];
}

# 30 runs into the same file
my $many = put( 'many.log', "newest run\n" );
session( 'many', $many, $_ / 24 ) for 1 .. 30;

# The last run is new, an earlier one is older than 60 days
my $aged = put( 'aged.log', "newest run\n" );
put( 'aged.log.gz', "archive\n" );
session( 'aged', $aged, $_ ) for 1, 90;

# Two log names write into the same file, one of them is not used anymore
my $names = put( 'names.log', "newest run\n" );
session( 'name-a', $names, 1 );
session( 'name-b', $names, 90 );

# The sessions of the plugin installation are always kept
my $install = put( 'install.log', "installed\n" );
session( 'Install', $install, 90, 'Plugin Installation' );
session( 'other', $install, 90 );

# As before: every run has its own file
my @own = map { put( "own$_.log", "run $_\n" ) } 1 .. 30;
session( 'own', $own[ $_ - 1 ], $_ / 24 ) for 1 .. 30;

# As before: all sessions of the file are too old
my $old = put( 'old.log', "old\n" );
put( 'old.log.gz', "archive\n" );
session( 'old', $old, $_ ) for 80, 90;

logdb_cleanup();

is( content($many), "newest run\n", 'more than 24 sessions: shared logfile is untouched' );
is( sessions('many'), 24, 'more than 24 sessions: 24 stay in the database' );
is( content($aged), "newest run\n", 'old session: shared logfile is untouched' );
ok( -e "$aged.gz", 'old session: archive is kept' );
is( sessions('aged'), 1, 'old session: removed from the database' );
is( content($names), "newest run\n", 'two log names: shared logfile is untouched' );
is( sessions('name-a') . sessions('name-b'), '10', 'two log names: only the old session is removed' );
is( content($install), "installed\n", 'file of a plugin installation is untouched' );
is( sessions('Install'), 1, 'plugin installation session is kept' );
is( scalar( grep { -e } @own[ 0 .. 23 ] ), 24, 'own files: newest 24 are kept' );
is( scalar( grep { -e } @own[ 24 .. 29 ] ), 0, 'own files: the others are deleted' );
is( sessions('own'), 24, 'own files: 24 sessions stay in the database' );
ok( !-e $old && !-e "$old.gz", 'only old sessions: file and archive are deleted' );
is( sessions('old'), 0, 'only old sessions: removed from the database' );

# The next run must not remove anything else
logdb_cleanup();
is( content($many), "newest run\n", 'second run: shared logfile is untouched' );
is( sessions('many'), 24, 'second run: sessions stay' );

done_testing();
