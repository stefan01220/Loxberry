#!/usr/bin/perl
# sbin/createtmpfsfoldersinit.sh runs at every boot and shutdown and writes its
# defaults to general.json. Runs a copy of the script in a temporary folder with
# the paths outside of LBHOMEDIR replaced, so nothing is mounted or changed.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON;

plan skip_all => 'jq is not installed' if ( system('command -v jq >/dev/null 2>&1') != 0 );

my $tmp  = tempdir( CLEANUP => 1 );
my $home = "$tmp/lb";
my $cfgfile = "$home/config/system/general.json";
make_path( "$home/config/system", "$home/log/system", "$home/log/system_tmpfs" );

sub slurp { open( my $fh, '<:raw', $_[0] ) or return; local $/; return scalar <$fh>; }
sub spew { my ( $f, $c ) = @_; open( my $fh, '>:raw', $f ) or die "$f: $!"; print $fh $c; close $fh; }

my $script = slurp("$FindBin::Bin/../../../sbin/createtmpfsfoldersinit.sh");
$script =~ s{/etc/environment}{$tmp/environment}g;
$script =~ s{/boot/dietpi/\.hw_model}{$tmp/hw_model}g;
spew( "$tmp/init.sh", $script );
spew( "$tmp/environment", "LBHOMEDIR=$home\n" );

# Hardware 20 is a virtual machine: the script stops after general.json
sub run {
	my ($model) = @_;
	spew( "$tmp/hw_model", "G_HW_MODEL=$model\n" );
	system("bash $tmp/init.sh stop >$tmp/out 2>&1");
}

my %config = (
	Base       => { Lang => 'de', Version => '4.0.1.8' },
	Miniserver => { 1 => { Name => 'Haus * Keller', Pass => 'two  spaces', Note => 'a\\nb "c" ü' } },
);
my $original = JSON->new->utf8->encode( \%config );

spew( $cfgfile, $original );
run(20);
my $new = eval { decode_json( slurp($cfgfile) ) } // {};
is_deeply( $new->{Miniserver}, decode_json($original)->{Miniserver}, 'the other values are unchanged' );
is_deeply( $new->{Log2ram},
	{ Manualconfigured => '0', Ramlog => "$home/log/ramlog", Size => '200M', Zl2r => 'true', Compalg => 'lz4', Logdisksize => '415M' },
	'the defaults are written' );

$config{Log2ram} = { Manualconfigured => '1', Size => '50M' };
my $manual = JSON->new->utf8->encode( \%config );
spew( $cfgfile, $manual );
run(20);
is( slurp($cfgfile), $manual, 'a manual configuration is not touched' );

my $damaged = substr( $original, 0, -5 );
spew( $cfgfile, $damaged );
run(20);
is( slurp($cfgfile), $damaged, 'a damaged file is kept' );
ok( !-e "$cfgfile.new", 'no temporary file is left' );

# jq fails while it writes, as with a full disk
make_path("$tmp/bin");
spew( "$tmp/bin/jq", "#!/bin/sh\nexit 2\n" );
chmod 0755, "$tmp/bin/jq";
spew( "$tmp/init_nojq.sh", $script =~ s{^(PATH="?)}{$1$tmp/bin:}mr );
spew( $cfgfile, $original );
system("bash $tmp/init_nojq.sh stop >$tmp/out 2>&1");
is( slurp($cfgfile), $original, 'the file is kept if jq fails' );

# Shutdown on a Raspberry Pi: the CloudDNS cache survives the RAM disk
spew( $cfgfile, $original );
spew( "$home/log/system_tmpfs/clouddns_cache.json", '{"cache":1}' );
run(4);
is( slurp("$home/log/system/clouddns_cache.bkp"), '{"cache":1}', 'the CloudDNS cache is saved' );

# Perl scripts die with a damaged cache, a reboot must not bring it back
my %damaged = ( truncated => '{"504F":{"IPAddress":"192', 'NUL bytes' => "\0" x 40, 'NUL bytes at the end' => '{"cache":1}' . "\0" x 40, 'no object' => '[]', empty => '' );
foreach my $kind ( sort keys %damaged ) {
	spew( "$home/log/system/clouddns_cache.bkp", '{"cache":1}' );
	spew( "$home/log/system_tmpfs/clouddns_cache.json", $damaged{$kind} );
	run(4);
	is_deeply( [ glob("$home/log/system/clouddns_cache.*") ], [], "CloudDNS cache, $kind: no backup" );
}

done_testing();
