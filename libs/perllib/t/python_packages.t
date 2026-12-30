#!/usr/bin/env perl
# Every Debian package the Python libraries need is in every packagesNN.txt
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Find;

my $root = "$FindBin::Bin/../../..";

# Python module => Debian package that installs it
my %package = (
	paho     => 'python3-paho-mqtt',
	requests => 'python3-requests',
	urllib3  => 'python3-requests',    # dependency of python3-requests
);

my $python = join( '|', map { quotemeta } sort keys %package );
my %used;
find(
	sub {
		return if ( !/\.py$/ );
		open( my $fh, '<', $_ ) or die "$File::Find::name: $!";
		while (<$fh>) {
			$used{$1} = 1 if ( /^\s*(?:import|from)\s+($python)\b/ );
		}
		close($fh);
	},
	"$root/libs/pythonlib/loxberry"
);
is_deeply( [ sort keys %used ], [ sort keys %package ], 'the libraries still use these modules' );

my @lists = glob("$root/packages[0-9]*.txt");
ok( scalar @lists, 'package lists found' );

foreach my $list (@lists) {
	my ($name) = $list =~ m{([^/]+)$};
	my %installed;
	open( my $fh, '<', $list ) or die "$list: $!";
	while (<$fh>) {
		$installed{$1} = 1 if ( /^ii\s+([^\s:]+)/ );
	}
	close($fh);
	foreach my $module ( sort keys %used ) {
		ok( $installed{ $package{$module} }, "$name has $package{$module} (import $module)" );
	}
}

done_testing();
