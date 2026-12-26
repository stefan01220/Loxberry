#!/usr/bin/env perl
# Log viewer tools/logfile.cgi: allowed folders and command line options
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);

my $repo   = abs_path("$FindBin::Bin/../../..");
my $viewer = "$repo/webfrontend/htmlauth/system/tools/logfile.cgi";
my $home   = abs_path( tempdir( CLEANUP => 1 ) );
my $tmp    = tempdir( DIR => '/tmp', CLEANUP => 1 );

make_path( map { "$home/$_" }
	qw(config/system data/system data/plugins/demo log/system_tmpfs log/plugins/demo templates webfrontend/html/tmp) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
symlink( "$repo/templates/system", "$home/templates/system" ) or die "templates/system: $!";
put( "$home/data/system/plugindatabase.json", '{"plugins":{}}' );

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

# Runs the viewer without a shell, returns its output (STDOUT)
sub run {
	my ( $web, @args ) = @_;
	local $ENV{LBHOMEDIR} = $home;
	delete local @ENV{qw(HTTP_HOST REQUEST_METHOD QUERY_STRING)};
	if ($web) {
		@ENV{qw(HTTP_HOST REQUEST_METHOD QUERY_STRING)} = ( 'loxberry', 'GET', shift @args );
	}
	open( my $fh, '-|', $^X, "-I$repo/libs/perllib", $viewer, @args ) or die "logfile.cgi: $!";
	local $/;
	my $out = <$fh>;
	close($fh);
	return $out // '';
}
sub web { return run( 1, @_ ) }
sub cli { return run( 0, @_ ) }

( my $tmprel = $tmp ) =~ s{^/tmp/}{};

# Browser: files in all allowed folders
put( "$home/log/plugins/demo/a.log",     "IN LOG\n" );
put( "$home/data/plugins/demo/b.log",    "IN DATA\n" );
# A file with the same name in /tmp would win, so the name is unique
put( "$home/webfrontend/html/tmp/$tmprel.log", "IN HTML TMP\n" );
put( "$tmp/d.log",                       "IN TMP\n" );
my $q = 'header=txt&format=plain&logfile=';
like( web("${q}plugins/demo/a.log"),               qr/^IN LOG$/m,      'log folder, relative' );
like( web("$q$home/log/plugins/demo/a.log"),       qr/^IN LOG$/m,      'log folder, absolute' );
like( web("$q$home/data/plugins/demo/b.log"),      qr/^IN DATA$/m,     'data folder, absolute' );
like( web("$q$tmprel.log"),                            qr/^IN HTML TMP$/m, 'html/tmp, relative' );
like( web("$q$home/webfrontend/html/tmp/$tmprel.log"),   qr/^IN HTML TMP$/m, 'html/tmp, absolute' );
like( web("$q$tmprel/d.log"),                      qr/^IN TMP$/m,      '/tmp, relative' );
like( web("$q$tmp/d.log"),                         qr/^IN TMP$/m,      '/tmp, absolute' );

# Not allowed or not there
foreach my $file ( '/etc/passwd', '/tmp/../etc/passwd', '../etc/passwd', "$tmp/missing.log" ) {
	my $out = web("$q$file");
	unlike( $out, qr/root:/, "$file: no content" );
	like( $out, qr/Logfile does not exist/, "$file: not found" );
}
like( web('format=plain'), qr{\AContent-Type: text/plain.*?\r?\n\r?\n.*must specify a logfile}s, 'no logfile: page with a header' );

# Command line
is( cli( '--logfile', "$tmp/d.log", '--header', 'none' ), "IN TMP\n", '--header none: only the log' );
like( cli( '--logfile', "$tmp/d.log" ), qr{Content-Type: text/html.*IN TMP}s, 'default header as before' );
like( web("header=none&format=plain&logfile=$tmprel/d.log"), qr{Content-Type: text/html.*IN TMP}s, 'a browser always gets a header' );

SKIP: {
	eval { require DBI; require DBD::SQLite; 1 } or skip 'DBD::SQLite is missing', 3;
	foreach my $name (qw(one two)) {
		put( "$home/mklog.pl", 'use LoxBerry::Log; my $log = LoxBerry::Log->new( package => "demo", name => $ARGV[0],'
			. ' filename => "$ENV{LBHOMEDIR}/log/plugins/demo/$ARGV[0].log", loglevel => 7 ); $log->LOGSTART("LOG $ARGV[0]"); $log->LOGEND("");' );
		local $ENV{LBHOMEDIR} = $home;
		is( system( $^X, "-I$repo/libs/perllib", "$home/mklog.pl", $name ), 0, "log $name written" );
	}
	like( cli(qw(--package demo --name one --header none)), qr/LOG one/, '--package and --name find the log' );
}

done_testing();
