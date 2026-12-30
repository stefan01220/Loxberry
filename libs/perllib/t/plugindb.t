#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Spec;
use File::Temp qw(tempdir);

BEGIN {
	$ENV{LBHOMEDIR} ||= '/tmp/loxberry_pm_test_home';
}

# LoxBerry/ lives beside t/ under libs/perllib/
use lib File::Spec->catdir( $FindBin::Bin, '..' );
use LoxBerry::System::PluginDB;

my $dbfile = File::Spec->catfile( tempdir( CLEANUP => 1 ), 'plugindatabase.json' );
open my $fh, '>', $dbfile or die "$dbfile: $!";
print $fh '{}';
close $fh;

sub plugin {
	my ($author, $name, $folder, %more) = @_;
	return LoxBerry::System::PluginDB->plugin(
		_dbfile => $dbfile, author_name => $author, author_email => "$author\@example.com",
		name => $name, folder => $folder, version => '1.0', title => $name, %more,
	);
}

sub found { return scalar( LoxBerry::System::PluginDB->search( _dbfile => $dbfile, @_ ) ); }

plugin( 'a', 'alpha', 'alpha' )->save;

#
# search(): all conditions by default, one of them with _operator => 'or'
#
is( found( name => 'alpha', folder => 'alpha' ), 1, 'and: name and folder match' );
is( found( name => 'alpha', folder => 'other' ), 0, 'and: only the name matches' );
is( found( name => 'alpha', folder => 'other', _operator => 'or' ), 1, 'or: only the name matches' );
is( found( name => 'other', folder => 'alpha', _operator => 'or' ), 1, 'or: only the folder matches' );
is( found( name => 'other', folder => 'other', _operator => 'or' ), 0, 'or: nothing matches' );

#
# A plugin renamed by the installer keeps its name and folder on an update
#
my $new = plugin( 'b', 'alpha', 'alpha' );
ok( $new->{_isnew}, 'same name of another author is a new plugin' );
$new->{name}   = 'alpha_123';
$new->{folder} = 'alpha_123';
$new->save;

my $update = plugin( 'b', 'alpha', 'alpha', version => '1.1', title => 'New title' );
ok( !$update->{_isnew}, 'update of the renamed plugin is recognized' );
is( $update->{name}, 'alpha_123', 'update keeps the name' );
is( $update->{folder}, 'alpha_123', 'update keeps the folder' );
is( $update->{version}, '1.1', 'update takes the new version' );
is( $update->{title}, 'New title', 'update takes the new title' );
$update->save;

my $reread = LoxBerry::System::PluginDB->plugin( _dbfile => $dbfile, md5 => $update->{md5} );
is( $reread->{name}, 'alpha_123', 'name in the database after the update' );
like( $reread->{directories}{lbpconfigdir}, qr{/alpha_123$}, 'directories in the database after the update' );
is( found( name => 'alpha' ), 1, 'the other plugin keeps its name' );

done_testing();
