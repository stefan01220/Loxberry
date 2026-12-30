#!/usr/bin/env perl
# check_securepin() and its failure counter log/system_tmpfs/securepin.errors.
# Offline: a fake "sudo" in PATH replaces the PIN verification, so no real
# helper script is run and no SecurePIN is needed.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Spec;
use File::Path qw( make_path );

my $home;
my @slept;
BEGIN {
	require File::Temp;
	$home = File::Temp::tempdir( CLEANUP => 1 );
	$ENV{LBHOMEDIR} = $home;
	# Record the delays instead of waiting for them
	*CORE::GLOBAL::sleep = sub { push @slept, $_[0]; return 0; };
}

use lib File::Spec->catdir( $FindBin::Bin, '..' );
use LoxBerry::System;
use JSON;

my $dir   = "$home/log/system_tmpfs";
my $file  = "$dir/securepin.errors";
my $calls = "$home/pincheck.calls";
make_path( $dir, "$home/fakebin" );

# Arguments of the fake sudo: <helper> checksecurepin <pin>
open( my $sfh, '>', "$home/fakebin/sudo" ) or die $!;
print $sfh "#!/bin/sh\necho x >> '$calls'\n[ \"\$3\" = right ]\n";
close($sfh);
chmod 0755, "$home/fakebin/sudo";
$ENV{PATH} = "$home/fakebin:$ENV{PATH}";

sub put {
	my ($content) = @_;
	chmod 0755, $dir;
	unlink $file;
	unlink $calls;
	return if (!defined $content);
	open( my $fh, '>', $file ) or die $!;
	print $fh $content;
	close($fh);
}

sub slurp {
	open( my $fh, '<', $file ) or return undef;
	local $/;
	return scalar <$fh>;
}

sub counter {
	my $data = eval { JSON::from_json( slurp() ) };
	return ref($data) eq 'HASH' ? $data : {};
}

sub pincheck_calls { return -e $calls ? ( -s $calls ) / 2 : 0; }

# Returns 'ok', the error code, or 'died'
sub check {
	my ($pin) = @_;
	my $rc = eval { LoxBerry::System::check_securepin($pin) };
	return 'died' if ($@);
	return defined $rc ? $rc : 'ok';
}

my %unreadable = (
	'NUL bytes'        => "\0" x 64,
	'truncated JSON'   => '{"failure_count":3,"failu',
	'trailing garbage' => '{"failure_count":1}}',
	'not an object'    => '[]',
);

for my $name ( sort keys %unreadable ) {
	put( $unreadable{$name} );
	is( check('right'), 'ok', "$name, right PIN: accepted" );
	ok( !-e $file, "$name, right PIN: counter file removed" );
	is( check('right'), 'ok', "$name, right PIN: second call accepted" );

	put( $unreadable{$name} );
	is( check('wrong'), 1, "$name, wrong PIN: rejected" );
	is( counter()->{failure_count}, 1, "$name, wrong PIN: counting restarts at 1" );
	is( check('wrong'), 1, "$name, wrong PIN: second call rejected" );
	is( counter()->{failure_count}, 2, "$name, wrong PIN: second call counted" );
}

for my $case ( [ 'no file', undef ], [ '0 byte file', '' ] ) {
	my ($name, $content) = @$case;
	put($content);
	is( check('right'), 'ok', "$name, right PIN: accepted" );
	is( check('right'), 'ok', "$name, right PIN: second call accepted" );

	put($content);
	is( check('wrong'), 1, "$name, wrong PIN: rejected" );
	is( check('wrong'), 1, "$name, wrong PIN: second call rejected" );
	is( counter()->{failure_count}, 2, "$name, wrong PIN: both counted" );
}

# Valid counter without lock: nothing is discarded
my $valid = '{"failure_count":2,"failure_time":1000}';
put($valid);
is( check('right'), 'ok', 'valid counter, right PIN: accepted' );
ok( !-e $file, 'valid counter, right PIN: counter file removed' );

put($valid);
@slept = ();
is( check('wrong'), 1, 'valid counter, wrong PIN: rejected' );
is( check('wrong'), 1, 'valid counter, wrong PIN: second call rejected' );
is( counter()->{failure_count}, 4, 'valid counter: count is continued' );
is( counter()->{failure_time}, 1000, 'valid counter: failure_time is kept' );
is_deeply( \@slept, [ 2, 3 ], 'valid counter: delay still grows' );

# The sixth failure locks, and the lock holds even for the right PIN
put(undef);
is_deeply( [ map { check('wrong') } 1 .. 6 ], [ 1, 1, 1, 1, 1, 3 ], 'sixth wrong PIN locks' );
is( check('right'), 3, 'locked after six failures: right PIN refused' );

# Active lock
my $locked = encode_json( { failure_count => 6, failure_time => time, locked => time } );
for my $pin ( 'right', 'wrong' ) {
	put($locked);
	is( check($pin), 3, "active lock, $pin PIN: refused" );
	is( check($pin), 3, "active lock, $pin PIN: second call refused" );
	is( pincheck_calls(), 0, "active lock, $pin PIN: PIN is not verified" );
	is( counter()->{locked}, decode_json($locked)->{locked}, "active lock, $pin PIN: lock unchanged" );
}

# Expired lock
my $expired = encode_json( { failure_count => 6, failure_time => 1000, locked => time - 301 } );
put($expired);
is( check('right'), 'ok', 'expired lock, right PIN: accepted' );
put($expired);
is( check('wrong'), 1, 'expired lock, wrong PIN: rejected' );
is( counter()->{failure_count}, 1, 'expired lock: counting restarts' );

SKIP: {
	skip 'file permission cases need a non-root user', 16 if ( $> == 0 );

	# Not removable, but writable: the file is emptied and counting works
	for my $pin ( 'right', 'wrong' ) {
		put( "\0" x 64 );
		chmod 0555, $dir;
		my $expect = $pin eq 'right' ? 'ok' : 1;
		is( check($pin), $expect, "not removable, $pin PIN: checked" );
		is( check($pin), $expect, "not removable, $pin PIN: second call checked" );
		ok( -e $file, "not removable, $pin PIN: file still there" );
	}
	is( counter()->{failure_count}, 2, 'not removable: failures are counted' );

	# Neither removable nor writable: the PIN is still checked, without counter
	for my $pin ( 'right', 'wrong' ) {
		put( "\0" x 64 );
		chmod 0444, $file;
		chmod 0555, $dir;
		my $expect = $pin eq 'right' ? 'ok' : 1;
		is( check($pin), $expect, "read-only, $pin PIN: checked" );
		is( check($pin), $expect, "read-only, $pin PIN: second call checked" );
		is( pincheck_calls(), 2, "read-only, $pin PIN: PIN verified both times" );
		is( slurp(), "\0" x 64, "read-only, $pin PIN: file untouched" );
	}

	# A lock in a file that cannot be changed keeps working
	put($locked);
	chmod 0444, $file;
	chmod 0555, $dir;
	is( check('right'), 3, 'read-only active lock: refused' );
}

chmod 0755, $dir;
done_testing();
