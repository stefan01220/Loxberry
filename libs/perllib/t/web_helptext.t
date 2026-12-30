#!/usr/bin/env perl
# Help text of LoxBerry::Web::lbheader(): help template or $main::helptext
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

# Minimal LoxBerry with one plugin. The pages run in their own process, because
# LoxBerry::System finds the plugin by the path of the script.
make_path( map { "$home/$_" }
	qw(config/system data/system log/system_tmpfs templates/plugins/demo/help templates/plugins/demo/lang
	templates/plugins/demo/en webfrontend/htmlauth/plugins/demo webfrontend/htmlauth/system) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
symlink( "$repo/templates/system", "$home/templates/system" ) or die "templates/system: $!";
put( 'data/system/plugindatabase.json',          '{"plugins":{}}' );
put( 'templates/plugins/demo/help/help.html',    '<b>FROM TEMPLATE <TMPL_VAR HELP.WORD></b>' );
put( 'templates/plugins/demo/lang/help_en.ini',  "[HELP]\nWORD=PHRASE\n" );
put( 'templates/plugins/demo/en/old.html',       '<b>FROM OLD TEMPLATE</b>' );

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

# Runs a page and returns its help panel state: which texts are in the output
sub page {
	my ( $code, $help, $path ) = @_;
	$path //= 'webfrontend/htmlauth/plugins/demo/index.cgi';
	put( $path, "use LoxBerry::System; use LoxBerry::Web;\n$code\n"
		. "LoxBerry::Web::lbheader('Demo', 'https://example.org/', '$help');\nprint \"BODY\\n\";\n" );
	local $ENV{LBHOMEDIR} = $home;
	my $out = qx("$^X" "-I$repo/libs/perllib" "$home/$path" 2>&1);
	is( $?, 0, 'page runs' ) or diag($out);
	like( $out, qr/BODY/, 'page is complete' );
	unlike( $out, qr/couldn't (?:open|read)|No such file/i, 'no error in the log' );
	return join( ',', $out =~ /(FROM TEMPLATE PHRASE|FROM OLD TEMPLATE|OWN TEXT|No further help available|<!--\$helptext-->)/g );
}

is( page( '', '' ), 'No further help available', 'no help: default text' );
is( page( '', '', 'webfrontend/htmlauth/system/demo.cgi' ), 'No further help available', 'no help on a system page: default text' );

is( page( '', 'help.html' ), 'FROM TEMPLATE PHRASE', 'help template with language file' );
is( page( '', 'old.html' ),  'FROM OLD TEMPLATE',    'help template in the language folder' );
is( page( 'our $helptext;', 'help.html' ),      'FROM TEMPLATE PHRASE', 'declared, but not set: help template' );
is( page( 'our $helptext = "";', 'help.html' ), 'FROM TEMPLATE PHRASE', 'empty: help template' );
is( page( 'our $helptext = "<b>OWN TEXT</b>";', '' ),          'OWN TEXT', 'own text without help template' );
is( page( 'our $helptext = "<b>OWN TEXT</b>";', 'help.html' ), 'OWN TEXT', 'own text wins over the help template' );
is( page( 'our $helptext = "<b>OWN TEXT</b>";', '', 'webfrontend/htmlauth/system/demo.cgi' ),
	'OWN TEXT', 'own text on a system page' );
is( page( '', '<!--$helptext-->' ), '<!--$helptext-->', 'placeholder for the legacy header.html stays' );

done_testing();
