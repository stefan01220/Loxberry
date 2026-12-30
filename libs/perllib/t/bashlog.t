#!/usr/bin/env perl
# libs/bashlib/loxberry_log.sh: names, files and messages with spaces
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs libs/bashlib php logs) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
copy( "$repo/libs/bashlib/initlog.php", "$home/libs/bashlib/initlog.php" ) or die "initlog.php: $!";
chmod( 0755, "$home/libs/bashlib/initlog.php" );
put( 'data/system/plugindatabase.json', '{"plugins":{"0123":{"md5":"0123","name":"demo","folder":"demo","title":"Demo",'
	. '"version":"1.0.0","author_name":"Test","author_email":"test@example.org","loglevel":"7","loglevels_enabled":"1"}}}' );
put( 'php/lb.ini', "include_path=$repo/libs/phplib\ndisplay_errors=stderr\n" );

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

# Runs a bash script that uses the library, returns its output (without stderr)
sub bash {
	my ($code) = @_;
	put( 'test.sh', ". '$repo/libs/bashlib/loxberry_log.sh'\nPACKAGE=demo\n$code\n" );
	local $ENV{LBHOMEDIR}        = $home;
	local $ENV{PHP_INI_SCAN_DIR} = ":$home/php";
	return scalar qx(cd "$home" && bash test.sh 2>stderr);
}

sub content {
	my ($file) = @_;
	open( my $fh, '<', $file ) or return '';
	local $/;
	return <$fh> // '';
}

# No spaces at all
my $file = "$home/logs/plain.log";
my $out  = bash(qq{NAME=plain\nFILENAME=$file\nLOGLEVEL=7\nLOGSTART "Start"\nLOGINF "Working"\nLOGEND "End"\necho "\$FILENAME|\${ARRLOGS[1.dbkey]}"});
like( $out, qr/^\Q$file\E\|\d+$/, 'plain: file name and database key' ) or diag( content("$home/stderr") );
like( content($file), qr/<LOGSTART>Start\n.*<INFO> Working\n.*<LOGEND> End\n/s, 'plain: all messages are in the log' );

# Name with a space, the log file is named by LoxBerry
$out = bash(qq{NAME="Daily Backup"\nLOGDIR=$home/logs\nLOGLEVEL=7\nLOGSTART "Start"\nLOGINF "Working"\nLOGEND "End"\necho "\$FILENAME"});
chomp $out;
like( $out, qr{^\Q$home\E/logs/\S+_Daily Backup\.log$}, 'name with a space: file name' );
like( content($out), qr/<LOGSTART>Start\n.*<INFO> Working\n.*<LOGEND> End\n/s, 'name with a space: all messages are in the log' );

# File name with a space
$file = "$home/logs/my file.log";
$out  = bash(qq{NAME=file\nFILENAME="$file"\nLOGLEVEL=7\nLOGSTART "Start"\nLOGINF "Working"\nLOGEND "End"\necho "\$FILENAME"});
is( $out, "$file\n", 'file with a space: file name' );
like( content($file), qr/<LOGSTART>Start\n.*<INFO> Working\n.*<LOGEND> End\n/s, 'file with a space: all messages are in the log' );

# Messages without quotes, like echo
$file = "$home/logs/words.log";
bash(qq{NAME=words\nFILENAME=$file\nLOGLEVEL=7\nLOGSTART Update of the data\nLOGINF All is well\nLOGEND Finished without errors});
like( content($file), qr/<LOGSTART>Update of the data\n/, 'LOGSTART writes all words' );
like( content($file), qr/<INFO> All is well\n/,           'LOGINF writes all words' );
like( content($file), qr/<LOGEND> Finished without errors\n/, 'LOGEND writes all words' );

# The script uses its own field separator
$file = "$home/logs/ifs.log";
$out  = bash(qq{IFS=,\nNAME=ifs\nFILENAME=$file\nLOGLEVEL=7\nLOGSTART Two words\nLOGEND "End"\necho "\$FILENAME|\$IFS|"});
is( $out, "$file|,|\n", 'own IFS: file name, IFS is not changed' );
like( content($file), qr/<LOGSTART>Two words\n.*<LOGEND> End\n/s, 'own IFS: all messages are in the log' );

# Append and a second log
put( 'logs/append.log', "old line\n" );
bash(qq{NAME=append\nFILENAME=$home/logs/append.log\nAPPEND=1\nLOGLEVEL=7\nLOGSTART "Start"\nLOGEND "End"});
like( content("$home/logs/append.log"), qr/^old line\n.*<LOGSTART>Start\n/s, 'APPEND keeps the old lines' );
bash(qq{LOGLEVEL=7\nNAME=one\nFILENAME=$home/logs/one.log\nLOGSTART "First"\nNAME=two\nFILENAME=$home/logs/two.log\nLOGSTART "Second"\nACTIVELOG=2\nLOGINF "to two"\nLOGEND "End two"\nACTIVELOG=1\nLOGINF "to one"\nLOGEND "End one"});
like( content("$home/logs/one.log"), qr/First\n.*to one\n.*End one\n/s,   'two logs: first' );
like( content("$home/logs/two.log"), qr/Second\n.*to two\n.*End two\n/s, 'two logs: second' );

# Without a file
is( bash(qq{NAME=nofile\nNOFILE=1\nLOGLEVEL=7\nLOGSTART "Start"\nLOGINF "Working"}), "<INFO> Working\n", 'NOFILE writes to stdout' );

# Critical messages are written at every level and raise the level, like in the other languages (#1758)
my %severe = ( LOGCRIT => [ 'CRITICAL', 2 ], LOGALERT => [ 'ALERT', 1 ], LOGEMERGE => [ 'EMERGE', 0 ] );
for my $function ( sort keys %severe ) {
	my ( $tag, $status ) = @{ $severe{$function} };
	for my $level ( 0 .. 2, 7 ) {
		$file = "$home/logs/$function$level.log";
		$out  = bash(qq{NAME=$function$level\nFILENAME=$file\nLOGLEVEL=$level\nLOGSTART "Start"\nLOGINF "before"\n$function "severe"\nLOGINF "after"\necho "\${ARRLOGS[1.status]}"\nLOGEND "End"});
		like( content($file), qr/^<\Q$tag\E> severe\n<INFO> after\n/m, "$function at level $level: written, level is raised" );
		is( $out, "$status\n", "$function at level $level: status" );
		is( scalar( content($file) =~ /before/ ) || 0, $level == 7 ? 1 : 0, "$function at level $level: other messages before it are filtered" );
	}
}
$file = "$home/logs/error1.log";
bash(qq{NAME=error1\nFILENAME=$file\nLOGLEVEL=1\nLOGSTART "Start"\nLOGERR "error"\nLOGEND "End"});
unlike( content($file), qr/<ERROR>/, 'LOGERR at level 1 is still filtered' );

done_testing();
