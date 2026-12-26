#!/usr/bin/env perl
# libs/phplib/loxberry_log.php: log level of a log without a loglevel parameter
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
put( 'php/lb.ini', "include_path=$repo/libs/phplib\ndisplay_errors=0\nlog_errors=0\n" );

# Plugins with the log levels error, off, "no log levels" and without an entry
my %level = ( three => '"loglevel":"3",', off => '"loglevel":"0",', minus => '"loglevel":"-1",', none => '' );
put( 'data/system/plugindatabase.json', '{"plugins":{' . join( ',', map {
	qq("$_":{"md5":"$_","name":"$_","folder":"$_","title":"$_",$level{$_}"version":"1.0.0","author_name":"Test","author_email":"test\@example.org"})
} sort keys %level ) . '}}' );

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

sub content {
	my ($file) = @_;
	open( my $fh, '<', "$home/$file" ) or return '';
	local $/;
	return <$fh> // '';
}

# Runs a script with the libraries of this repository, returns its stderr
sub run {
	my ( $command, $file, $code ) = @_;
	put( $file, $code );
	local $ENV{LBHOMEDIR}        = $home;
	local $ENV{PHP_INI_SCAN_DIR} = ":$home/php";
	system(qq(cd "$home" && $command $file >stdout 2>stderr));
	return content('stderr');
}

sub logfile {
	my ( $package, $more ) = @_;
	unlink "$home/logs/test.log";
	my $err = run( 'php', 'test.php', qq(<?php
require_once "loxberry_log.php";
\$log = LBLog::newLog(["package" => "$package", "name" => "Test", "filename" => "$home/logs/test.log"$more]);
LOGSTART("Start"); LOGERR("an error"); LOGDEB("a detail"); LOGEND("End");
echo \$log->loglevel;
) );
	diag($err) if $err ne '';
	return content('logs/test.log');
}

my $all = qr/<LOGSTART>Start\n.*an error\n.*a detail\n.*<LOGEND> End\n/s;

like( logfile( 'core', '' ), $all, 'package without a plugin: everything is in the log' );
is( content('stdout'), 7, 'package without a plugin: level 7' );
like( logfile( 'none', '' ), $all, 'plugin without a log level: everything is in the log' );
my $log = logfile( 'three', '' );
like( $log, qr/an error\n/, 'plugin with level 3: errors are in the log' );
unlike( $log, qr/a detail/, 'plugin with level 3: debug messages are not' );
is( logfile( 'off', '' ), '', 'plugin with level 0: no log' );
is( logfile( 'core', ', "loglevel" => 0' ), '', 'given level 0: no log' );
$log = logfile( 'core', ', "loglevel" => 3' );
like( $log, qr/an error\n/, 'given level 3: errors are in the log' );
unlike( $log, qr/a detail/, 'given level 3: debug messages are not' );

# Log functions without a log object write to stderr
sub without_object {
	my ($plugin) = @_;
	return run( 'php', 'test.php', qq(<?php
require_once "loxberry_log.php";
\$lbpplugindir = $plugin;
LOGERR("an error"); LOGDEB("a detail");
) );
}
like( without_object('null'), qr/^\S+ <ERROR> an error\n\S+ a detail\n$/, 'no log object: everything on stderr' );
like( without_object('"minus"'), qr/^\S+ <ERROR> an error\n\S+ a detail\n$/, 'no log object, plugin without log levels: everything on stderr' );
like( without_object('"three"'), qr/^\S+ <ERROR> an error\n$/, 'no log object, plugin with level 3: only the error' );
is( without_object('"off"'), '', 'no log object, plugin with level 0: nothing' );

# Bash scripts use the PHP library for the first and the last lines
run( 'bash', 'test.sh', qq(. "$repo/libs/bashlib/loxberry_log.sh"
PACKAGE=core\nNAME=Test\nFILENAME=$home/logs/bash.log\nLOGLEVEL=7
LOGSTART "Start"\nLOGINF "Working"\nLOGEND "End"\n) );
like( content('logs/bash.log'), qr/<LOGSTART>Start\n.*<INFO> Working\n.*<LOGEND> End\n/s, 'bash: first and last lines are in the log' );

done_testing();
