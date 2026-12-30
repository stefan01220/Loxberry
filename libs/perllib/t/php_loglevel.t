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

# Plugins with the log levels debug, error, off, "no log levels" and without an entry
my %level = ( seven => '"loglevel":"7",', three => '"loglevel":"3",', off => '"loglevel":"0",', minus => '"loglevel":"-1",', none => '' );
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

# Critical messages are always written, and everything after them up to INFO
sub severe {
	my ( $function, $level ) = @_;
	unlink "$home/logs/test.log";
	my $err = run( 'php', 'test.php', qq(<?php
require_once "loxberry_log.php";
\$log = LBLog::newLog(["package" => "core", "name" => "Test", "filename" => "$home/logs/test.log", "loglevel" => $level]);
LOGSTART("Start"); LOGWARN("before"); $function("it burns"); LOGINF("after"); LOGDEB("a detail"); LOGEND("End");
echo \$log->ATTENTIONMESSAGES;
) );
	diag($err) if $err ne '';
	return content('logs/test.log');
}
my %tag = ( LOGCRIT => 'CRITICAL', LOGALERT => 'ALERT', LOGEMERG => 'EMERGE' );
foreach my $function ( sort keys %tag ) {
	foreach my $level ( 0, 1, 3 ) {
		$log = severe( $function, $level );
		like( $log, qr/<$tag{$function}> it burns\n<INFO> after\n<LOGEND> End\n/, "$function with level $level: written, also what follows" );
		unlike( $log, qr/before|a detail/, "$function with level $level: no warning before, no debug message after" );
	}
	like( content('stdout'), qr/^<$tag{$function}> it burns$/m, "$function: name of the severity in the attention messages" );
}
like( severe( 'LOGCRIT', 7 ), qr/before\n.*it burns\n.*after\n.*a detail\n/s, 'LOGCRIT with level 7: debug messages stay' );

# The level stays, also if the plugin database changes afterwards
unlink "$home/logs/test.log";
run( 'php', 'test.php', qq(<?php
require_once "loxberry_log.php";
\$log = LBLog::newLog(["package" => "off", "name" => "Test", "filename" => "$home/logs/test.log"]);
LOGSTART("Start"); LOGCRIT("it burns");
touch(PLUGINDATABASE, time() + 100); \$plugindb_timestamp = 0;
LOGINF("after"); LOGEND("End");
) );
like( content('logs/test.log'), qr/<CRITICAL> it burns\n<INFO> after\n/, 'plugin with level 0: still written after a change of the plugin database' );

# STATUS() returns the worst severity and does not change it
sub status {
	my ($code) = @_;
	my $err = run( 'php', 'test.php', qq(<?php
require_once "loxberry_log.php";
\$log = LBLog::newLog(["package" => "core", "name" => "Test", "filename" => "$home/logs/test.log"]);
$code
echo json_encode(\$log->STATUS());
) );
	diag($err) if $err ne '';
	( my $out = content('stdout') ) =~ s/"//g;
	return $out;
}
is( status(''), 'null', 'STATUS(): null before the first message' );
is( status('LOGWARN("w"); $log->STATUS();'), 4, 'STATUS(): reading it keeps the status' );
is( status('LOGWARN("w"); $log->STATUS(3);'), 3, 'STATUS(3) after a warning: 3' );
is( status('LOGWARN("w"); $log->STATUS(6);'), 4, 'STATUS(6) after a warning: still 4' );
is( status('LOGEMERG("e"); $log->STATUS(3);'), 0, 'STATUS(3) after an emergency: still 0' );
is( status('$log->STATUS(""); $log->STATUS(3);'), 3, 'STATUS("") is ignored' );

# A finished session cannot be continued with its dbkey. The script must go on,
# without a new session and with the finished one unchanged.
sub finished {
	my ( $args, $code ) = @_;
	unlink "$home/logs/other.log";
	run( 'php', 'test.php', qq(<?php
require_once "loxberry_log.php";
function sessions() {
	\$db = new SQLite3(LBHOMEDIR . "/log/system_tmpfs/logs_sqlite.dat");
	\$all = [];
	\$res = \$db->query("SELECT * FROM logs");
	while (\$row = \$res->fetchArray(SQLITE3_NUM)) { \$all[] = \$row; }
	\$db->close();
	return json_encode(\$all);
}
\$log = LBLog::newLog(["package" => "core", "name" => "Test", "filename" => "$home/logs/test.log"]);
LOGSTART("Start"); LOGEND("End");
\$key = \$log->dbkey; \$before = sessions();
// chown() warns if the test computer has no user loxberry
set_error_handler(function (\$no, \$text) { if (strpos(\$text, "chown") !== 0) { echo "warning: \$text\n"; } return true; });
\$log = LBLog::newLog([$args]);
$code
\$log = null; \$stdLog = null;
echo sessions() === \$before ? "same sessions" : "changed sessions";
) );
	return content('stdout');
}
my %dbkey = (
	'dbkey of a finished session'                 => '"dbkey" => $key',
	'empty dbkey'                                 => '"dbkey" => ""',
	'dbkey of a finished session with a filename' => qq("dbkey" => \$key, "filename" => "$home/logs/other.log"),
);
foreach my $case ( sort keys %dbkey ) {
	foreach my $call ( '$log->CRIT("it burns");', '$log->ALERT("it burns");', '$log->EMERG("it burns");', '$log->ERR("an error");', '$log->LOGEND("End");' ) {
		# LOGEND says "Object is not initialized." here
		like( finished( $dbkey{$case}, $call ), qr/^(Object is not initialized\.)?same sessions$/, "$case: script goes on after $call" );
		like( content('logs/other.log'), qr/^<(CRITICAL|ALERT|EMERGE)> it burns\n$/, "$case: $call is in the file" ) if $case =~ /filename/ and $call =~ /burns/;
	}
}

# Without a loglevel parameter the level of the plugin applies there too
foreach my $key ( '$key', '""' ) {
	my $args = qq("name" => "Test", "filename" => "$home/logs/other.log", "dbkey" => $key);
	my $code = '$log->INF("info"); $log->ERR("an error"); $log->LOGEND("End");';
	my $file = qr/^<INFO> info\n<ERROR> an error\n<LOGEND> End\n<LOGEND> .* TASK FINISHED\n$/;

	unlike( finished( qq("package" => "seven", $args), $code ), qr/warning:/, "dbkey $key, plugin with level 7: no PHP warning" );
	like( content('logs/other.log'), $file, "dbkey $key, plugin with level 7: everything is in the file" );
	unlike( finished( $args, qq(\$lbpplugindir = "seven"; $code) ), qr/warning:/, "dbkey $key, in the plugin without package: no PHP warning" );
	like( content('logs/other.log'), $file, "dbkey $key, in the plugin without package: everything is in the file" );
	finished( qq("package" => "three", $args), $code );
	like( content('logs/other.log'), qr/^<ERROR> an error\n<LOGEND> End\n/, "dbkey $key, plugin with level 3: only the error" );
	finished( qq("package" => "off", $args), $code );
	is( content('logs/other.log'), '', "dbkey $key, plugin with level 0: nothing" );
	finished( qq("package" => "seven", $args), '$log->CRIT("it burns"); $log->DEB("a detail");' );
	like( content('logs/other.log'), qr/^<CRITICAL> it burns\na detail\n$/, "dbkey $key, plugin with level 7: debug messages after CRIT stay" );
}

# Bash scripts use the PHP library for the first and the last lines
run( 'bash', 'test.sh', qq(. "$repo/libs/bashlib/loxberry_log.sh"
PACKAGE=core\nNAME=Test\nFILENAME=$home/logs/bash.log\nLOGLEVEL=7
LOGSTART "Start"\nLOGINF "Working"\nLOGEND "End"\n) );
like( content('logs/bash.log'), qr/<LOGSTART>Start\n.*<INFO> Working\n.*<LOGEND> End\n/s, 'bash: first and last lines are in the log' );

done_testing();
