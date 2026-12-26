#!/usr/bin/env perl
# Log database: titles and file names with special characters, and LOGEND closes
# the right session (Perl, PHP and Python library)
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use DBI;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs php logs) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
put( 'data/system/plugindatabase.json', '{"plugins":{}}' );
put( 'php/lb.ini', "include_path=$repo/libs/phplib\ndisplay_errors=0\nlog_errors=0\n" );

$ENV{LBHOMEDIR}        = $home;
$ENV{PHP_INI_SCAN_DIR} = ":$home/php";
$ENV{PERL5LIB}         = "$repo/libs/perllib";
$ENV{PYTHONPATH}       = "$repo/libs/pythonlib";

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

# Every script runs in its own process, like on a LoxBerry
sub run {
	my ( $lang, $code ) = @_;
	$code = "<?php\nrequire_once 'loxberry_log.php';\n$code" if $lang eq 'php';
	$code = "use LoxBerry::Log;\n$code" if $lang eq 'perl';
	$code = "from loxberry import log\n$code" if $lang eq 'python3';
	put( 'script', $code );
	system(qq(cd "$home" && $lang script >stdout 2>stderr));
	return $?;
}

sub db { return DBI->connect( "dbi:SQLite:dbname=$home/log/system_tmpfs/logs_sqlite.dat", '', '', { RaiseError => 1 } ) }

# Session of an earlier script, returns its key
sub session {
	my ( $file, $start ) = @_;
	my $dbh = db();
	$dbh->do( 'INSERT INTO logs (PACKAGE, NAME, FILENAME, LOGSTART, LASTMODIFIED) VALUES (?, ?, ?, ?, ?)',
		undef, 'core', 'Test', "$home/logs/$file", $start, $start );
	return $dbh->sqlite_last_insert_rowid();
}

sub finished {
	my ($key) = @_;
	return ( db()->selectrow_array( 'SELECT LOGEND FROM logs WHERE LOGKEY = ?', undef, $key ) )[0] ? 1 : 0;
}

sub title {
	my ($file) = @_;
	return ( db()->selectrow_array( "SELECT value FROM logs_attr JOIN logs ON LOGKEY = keyref WHERE FILENAME = ? AND attrib = 'LOGSTARTMESSAGE'",
		undef, "$home/logs/$file" ) )[0];
}

# Creates the tables
run( 'perl', 'LoxBerry::Log::log_db_init_database();' );

my %new = (
	perl => sub { my ( $file, $more ) = @_; return qq(my \$log = LoxBerry::Log->new( package => 'core', name => 'Test', filename => "$home/logs/$file", loglevel => 7, $more );\n) },
	php  => sub { my ( $file, $more ) = @_; $more =~ s/(\w+) =>/'$1' =>/g; return qq(\$log = LBLog::newLog( ['package' => 'core', 'name' => 'Test', 'filename' => "$home/logs/$file", 'loglevel' => 7, $more] );\n) },
	python3 => sub { my ( $file, $more ) = @_; $more =~ s/(\w+) =>/$1 =/g; return qq(l = log.LBLog( package='core', name='Test', filename="$home/logs/$file", loglevel=7, $more )\n) },
);
my %call = ( perl => '$log->', php => '$log->', python3 => 'l.' );
my %end  = ( perl => ';', php => ';', python3 => '' );

foreach my $lang (qw(perl php)) {
	# The title is needed while the script runs, so look before LOGEND
	run( $lang, $new{$lang}->( "$lang-title.log", '' ) . qq(\$log->LOGSTART("Start"); \$log->logtitle("Backup of Tom's house (50%)");) );
	is( title("$lang-title.log"), "Backup of Tom's house (50%)", "$lang: title with an apostrophe" );
	run( $lang, $new{$lang}->( "$lang-notitle.log", '' ) . qq(\$log->LOGSTART(); \$log->logtitle("Title");) );
	is( title("$lang-notitle.log"), 'Title', "$lang: title of a log that was started without a message" );

	# A script that knows its session, while another one writes to the same file
	my $key   = session( "$lang-same.log", '2026-01-01 10:00:00' );
	my $other = session( "$lang-same.log", '2026-01-01 11:00:00' );
	run( $lang, $new{$lang}->( "$lang-same.log", "append => 1, dbkey => $key" ) . qq(\$log->LOGEND("End");) );
	is( finished($key) . finished($other), '10', "$lang: LOGEND closes the session of the given key" );
}

foreach my $lang (qw(perl php python3)) {
	my $end = $call{$lang} . 'LOGEND("End")' . $end{$lang};

	# "_" is a placeholder for LIKE
	my $key   = session( "${lang}_1.log", '2026-01-01 10:00:00' );
	my $other = session( "$lang-1.log",   '2026-01-01 11:00:00' );
	run( $lang, $new{$lang}->( "${lang}_1.log", 'append => 1' ) . $end );
	is( finished($key) . finished($other), '10', "$lang: LOGEND closes the session of its own file" );

	$key = session( "$lang Tom's.log", '2026-01-01 10:00:00' );
	is( run( $lang, $new{$lang}->( "$lang Tom's.log", 'append => 1' ) . $end ), 0, "$lang: file name with an apostrophe" );
	is( finished($key), 1, "$lang: LOGEND closes this session" );
}

done_testing();
