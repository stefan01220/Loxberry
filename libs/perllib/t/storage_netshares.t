#!/usr/bin/env perl
# get_netshares() in Perl, PHP and Python: the cache respects the filter
# "only writable shares"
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

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs system/storage/smb/nas/data system/storage/usb) );
copy( "$repo/config/system/general.json.default", "$home/config/system/general.json" ) or die "general.json: $!";
# Nobody can create files in /proc, not even root
symlink( '/proc', "$home/system/storage/smb/nas/readonly" ) or die "symlink: $!";

# Each script prints one line per call: the names of the shares it got
my %code = (
	perl => <<'PERL',
use LoxBerry::System; use LoxBerry::Storage;
sub show { print join( ',', sort map { $_->{NETSHARE_SHARENAME} } @_ ), "\n" }
show( LoxBerry::Storage::get_netshares(CALLS) );
PERL
	php => <<'PHP',
<?php require_once "loxberry_storage.php";
function show($s) { $n = array_column($s, 'NETSHARE_SHARENAME'); sort($n); echo implode(',', $n) . "\n"; }
show( get_netshares(CALLS) );
PHP
	python => <<'PYTHON',
from loxberry import storage
def show(s): print(','.join(sorted(x['NETSHARE_SHARENAME'] for x in s)))
show( storage.get_netshares(CALLS) )
PYTHON
);
my %command = (
	perl   => [ $^X, "-I$repo/libs/perllib" ],
	php    => [ 'php', '-d', "include_path=$repo/libs/phplib", '-d', 'display_errors=stderr' ],
	python => ['python3'],
);

sub run {
	my ( $lang, @calls ) = @_;
	my ( $head, $call ) = $code{$lang} =~ /^(.*\n)(show\( .*\n)\z/s;
	my $script = $head;
	foreach my $args (@calls) { ( my $line = $call ) =~ s/CALLS/$args/; $script .= $line; }
	open( my $fh, '>', "$home/test.$lang" ) or die $!;
	print $fh $script;
	close $fh;
	local $ENV{LBHOMEDIR}  = $home;
	local $ENV{PYTHONPATH} = "$repo/libs/pythonlib";
	open( my $pipe, '-|', @{ $command{$lang} }, "$home/test.$lang" ) or die "$lang: $!";
	my @lines = <$pipe>;
	close $pipe;
	chomp @lines;
	return \@lines;
}

foreach my $lang (qw(perl php python)) {
	is_deeply( run( $lang, 0, 1, 0 ), [ 'data,readonly', 'data', 'data,readonly' ], "$lang: all shares first, then only writable ones" );
	is_deeply( run( $lang, 1, 0, 1 ), [ 'data', 'data,readonly', 'data' ], "$lang: only writable shares first, then all" );
	is_deeply( run( $lang, 1, '0, 1', 1 ), [ 'data', 'data,readonly', 'data' ], "$lang: with a forced reload" );
}

done_testing();
