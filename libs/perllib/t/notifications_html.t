#!/usr/bin/env perl
# LoxBerry::Log::get_notifications_html(): works without LoxBerry::Web, shows the requested type
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);

eval { require DBD::SQLite; require HTML::Template; 1 } or plan skip_all => "DBD::SQLite and HTML::Template needed";

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs templates) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
symlink( "$repo/templates/system", "$home/templates/system" ) or die "templates/system: $!";
open( my $fh, '>', "$home/data/system/plugindatabase.json" ) or die $!;
print $fh '{"plugins":{}}';
close($fh);

# Every call runs in its own process, only with LoxBerry::Log
sub run {
	my ($code) = @_;
	open( my $script, '>', "$home/run.pl" ) or die $!;
	print $script "use LoxBerry::System; use LoxBerry::Log;\n$code\nprint \"\\nEND\\n\";\n";
	close($script);
	local $ENV{LBHOMEDIR} = $home;
	my $out = qx("$^X" "-I$repo/libs/perllib" "$home/run.pl" 2>&1);
	like( $out, qr/^END$/m, 'script runs to its end' ) or diag($out);
	return $out;
}

# Which of the test messages are in the block, or "nothing" without a block
sub shown {
	my ($args) = @_;
	my $out = run("print LoxBerry::Log::get_notifications_html($args) // '';");
	return 'nothing' if $out !~ /id="notificationBlock"/;
	return join( ',', sort $out =~ /(TEXT-(?:ERROR|INFO|OTHER))/g );
}

run( q{notify('demo', 'both', 'TEXT-ERROR', 1); notify('demo', 'both', 'TEXT-INFO');}
	. q{notify('demo', 'infoonly', 'TEXT-OTHER');} );

is( shown("'demo', 'both'"),              'TEXT-ERROR,TEXT-INFO', 'no type: both' );
is( shown("'demo', 'both', 'all'"),       'TEXT-ERROR,TEXT-INFO', 'type all: both' );
is( shown("'demo', 'both', '$_'"),        'TEXT-ERROR',           "type $_: only errors" ) for qw(2 err error errors);
is( shown("'demo', 'both', '$_'"),        'TEXT-INFO',            "type $_: only infos" ) for qw(1 inf info infos);
is( shown("'demo', 'infoonly', 'error'"), 'nothing',              'no notification of this type: nothing' );
is( shown("'demo', 'unknown'"),           'nothing',              'no notification at all: nothing' );
is( shown(''), 'TEXT-ERROR,TEXT-INFO,TEXT-OTHER', 'without a package: everything' );

done_testing();
