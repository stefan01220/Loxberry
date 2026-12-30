#!/usr/bin/perl
# Runs the shipped MQTT transformer moving_minmaxavg.php like the MQTT gateway
# does: one call per value, the values are kept in bin/mqtt/datastore.
use strict;
use warnings;
use Test::More;
use File::Basename;
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use JSON;

my $repo = File::Spec->rel2abs( dirname(__FILE__) . '/../../..' );
my $script = "$repo/bin/mqtt/transform/shipped/udpin/generic/moving_minmaxavg.php";
my $php = $ENV{PHP_BIN} || 'php';
plan skip_all => 'php not found' if ( system("$php -v >/dev/null 2>&1") != 0 );

my $home = tempdir( CLEANUP => 1 );
make_path("$home/bin/mqtt");
$ENV{LBHOMEDIR} = $home;
my $stderr = "$home/stderr";

# Returns the result and the settings the transformer sends
sub call {
	my ($topic, $message) = @_;
	my $out = qx($php -d include_path=$repo/libs/phplib -d display_errors=stderr $script '$topic#$message' 2>$stderr);
	my ($result) = $out =~ /^\Q$topic\E#(.*)$/m;
	my ($settings) = $out =~ /^\Q$topic\E_Settings#(.*)$/m;
	return ( $result ? decode_json($result) : undef, $settings ? decode_json($settings) : undef );
}
sub errors { open( my $fh, '<', $stderr ) or return ''; local $/; return <$fh> // ''; }
sub file { my $f = shift; return "$home/bin/mqtt/datastore/moving_minmax_$f.json"; }
sub store {
	my ($name, $content) = @_;
	make_path("$home/bin/mqtt/datastore");
	open( my $fh, '>', file($name) ) or die $!;
	print $fh ref($content) ? encode_json($content) : $content;
	close $fh;
}
sub series { my $r; ($r) = call( $_[0], "set:$_ base:count range:10" ) foreach ( @{ $_[1] } ); return $r; }

# A new topic
my ($r, $s) = call( 'new', 'set:5 base:count range:3' );
ok( $r, 'first value of a new topic gives a result' ) or diag( errors() );
is( $r->{avg}, 5, 'avg of the first value' );
is( $r->{count}, 1, 'count of the first value' );
is( errors(), '', 'nothing on stderr' );

# Zero is a value
$r = series( 'zero_first', [ 0, 5 ] );
is( $r->{min}, 0, 'min of 0, 5' );
$r = series( 'zero_mid', [ 5, 0, 3 ] );
is( $r->{min}, 0, 'min of 5, 0, 3' );
is( $r->{max}, 5, 'max of 5, 0, 3' );
$r = series( 'zero_max', [ -3, 0, -5 ] );
is( $r->{max}, 0, 'max of -3, 0, -5' );
is( $r->{min}, -5, 'min of -3, 0, -5' );
$r = series( 'float', [ 1.5, -2.5, 4 ] );
is( $r->{avg}, 1, 'avg of 1.5, -2.5, 4' );
is( $r->{sum}, 3, 'sum of 1.5, -2.5, 4' );

# Range by count
call( 'cnt', "set:$_ base:count range:2" ) foreach ( 100, 1 );
($r) = call( 'cnt', 'set:3 base:count range:2' );
is( $r->{count}, 2, 'only the last 2 values are kept' );
is( $r->{max}, 3, 'max without the dropped value' );
($r) = call( 'cnt', 'get' );
is( $r->{avg}, 2, 'get returns the result again' );
is( $r->{count}, 2, 'get does not add a value' );

# Range by time: 1 for 9 s, 10 for 1 s is 1.9 (example of the wiki)
my $now = time();
store( 'wtime', { Settings => { range_base => 'time', range_time => 60 }, dataset => [
	{ value => "1", timestamp => $now-100 }, { value => "1", timestamp => $now-10 }, { value => "10", timestamp => $now-1 } ] } );
($r) = call( 'wtime', 'get' );
is( $r->{count}, 2, 'time: value out of range is dropped' );
ok( $r->{avg} >= 1.8 && $r->{avg} < 4, "time: weighted average ($r->{avg})" );
store( 'wold', { Settings => { range_base => 'time', range_time => 60 }, dataset => [ { value => "7", timestamp => $now-600 } ] } );
($r) = call( 'wold', 'get' );
is( $r->{outofrange}, 1, 'time: last value is kept and reported as out of range' );
is( $r->{max}, 7, 'time: max of the kept value' );

# Time units
my %units = ( '90' => 90, '5m' => 300, '3h' => 10800, '1d' => 86400, '2w' => 1209600, '1M' => 2592000, '1Y' => 31536000 );
foreach my $unit ( sort keys %units ) {
	(undef, $s) = call( "unit$unit", "set:1 base:time range:$unit" );
	is( $s->{range_time}, $units{$unit}, "range:$unit" );
}

# Nothing stored, damaged file, no number
foreach my $base ( 'count', 'time' ) {
	($r) = call( "empty$base", "get base:$base range:5" );
	is( $r && $r->{count}, 0, "get without values, base:$base" ) or diag( errors() );
}
store( 'broken', '' );
($r) = call( 'broken', 'set:4 base:count range:5' );
is( $r->{max}, 4, 'empty data file' );
series( 'nonum', [ 2 ] );
($r) = call( 'nonum', 'set: base:count range:10' );
is( $r->{count}, 1, 'an empty value is ignored' );
like( errors(), qr/not a number/, 'and reported' );
store( 'oldnonum', { dataset => [ { value => "", timestamp => $now }, { value => "6", timestamp => $now } ] } );
($r) = call( 'oldnonum', 'set:8 base:count range:10' );
is( $r->{avg}, 7, 'values that are no numbers in an old file are skipped' );

done_testing();
