#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Spec;

# LoxBerry/ lives beside t/ under libs/perllib/
use lib File::Spec->catdir( $FindBin::Bin, '..' );
use LoxBerry::LoxoneTemplateBuilder;

# Attribute value of the first element with this tag
sub attr {
	my ($xml, $tag, $name, $nr) = @_;
	$nr ||= 1;
	my @el = $xml =~ /<$tag\s([^>]*)>/g;
	my $el = $el[$nr-1] // return undef;
	return $el =~ /(?:^|\s)$name="([^"]*)"/ ? $1 : undef;
}

subtest 'VirtualInUdp: 0 is a value, not "use the default"' => sub {
	my $VI = LoxBerry::LoxoneTemplateBuilder->VirtualInUdp( Title => "T", Port => 7777 );
	$VI->VirtualInUdpCmd( Title => "pct", Check => '\ipct=\i\v', MinVal => 0, MaxVal => 100, SourceValHigh => 0, DestValHigh => "0" );
	$VI->VirtualInUdpCmd( Title => "dflt", Check => "" );
	my $xml = $VI->output;
	is( attr($xml, 'VirtualInUdpCmd', 'MinVal'), '0', 'MinVal 0 is kept' );
	is( attr($xml, 'VirtualInUdpCmd', 'MaxVal'), '100', 'MaxVal is kept' );
	is( attr($xml, 'VirtualInUdpCmd', 'SourceValHigh'), '0', 'SourceValHigh 0 is kept' );
	is( attr($xml, 'VirtualInUdpCmd', 'DestValHigh'), '0', 'DestValHigh "0" is kept' );
	is( attr($xml, 'VirtualInUdpCmd', 'MinVal', 2), '-2147483647', 'MinVal default without a value' );
	is( attr($xml, 'VirtualInUdpCmd', 'SourceValHigh', 2), '100', 'SourceValHigh default without a value' );
	is( attr($xml, 'VirtualInUdp', 'Port'), '7777', 'port' );
};

subtest 'VirtualInHttp: empty string still means default' => sub {
	my $VI = LoxBerry::LoxoneTemplateBuilder->VirtualInHttp( Title => "H", PollingTime => "" );
	$VI->VirtualInHttpCmd( Title => "a", MinVal => "", DefVal => 0 );
	my $xml = $VI->output;
	is( attr($xml, 'VirtualInHttp', 'PollingTime'), '60', 'PollingTime "" -> 60' );
	is( attr($xml, 'VirtualInHttpCmd', 'MinVal'), '-2147483647', 'MinVal "" -> default' );
	is( attr($xml, 'VirtualInHttpCmd', 'DefVal'), '0', 'DefVal 0' );
	is( attr($xml, 'VirtualInHttpCmd', 'Analog'), 'true', 'Analog default true' );
};

subtest 'VirtualOut: command "0" is kept' => sub {
	my $VO = LoxBerry::LoxoneTemplateBuilder->VirtualOut( Title => "O", Address => "/dev/udp/1.2.3.4/7000" );
	$VO->VirtualOutCmd( Title => "off", CmdOn => "0", CmdOff => "1", Repeat => 0 );
	my $xml = $VO->output;
	is( attr($xml, 'VirtualOutCmd', 'CmdOn'), '0', 'CmdOn "0"' );
	is( attr($xml, 'VirtualOutCmd', 'CmdOff'), '1', 'CmdOff "1"' );
	is( attr($xml, 'VirtualOutCmd', 'CmdOnMethod'), 'GET', 'CmdOnMethod default' );
};

subtest 'getter returns command n (1-based, like delete)' => sub {
	for my $type ( qw(VirtualInHttp VirtualInUdp VirtualOut) ) {
		my $obj = LoxBerry::LoxoneTemplateBuilder->$type( Title => "G" );
		my $cmd = $type . 'Cmd';
		$obj->$cmd( Title => "first" );
		$obj->$cmd( Title => "second" );
		$obj->$cmd( Title => "third" );
		is( $obj->$cmd(1)->{Title}, 'first',  "$type: 1 -> first" );
		is( $obj->$cmd(2)->{Title}, 'second', "$type: 2 -> second" );
		is( $obj->$cmd(3)->{Title}, 'third',  "$type: 3 -> third" );
		is( $obj->$cmd(4), undef, "$type: 4 -> undef" );
		is( $obj->$cmd(0), undef, "$type: 0 -> undef, not the last one" );
		ok( $obj->delete(2), "$type: delete 2" );
		unlike( $obj->output, qr/Title="second"/, "$type: deleted command not in output" );
	}
};

subtest 'htmltable lists the commands of every type' => sub {
	my $VI = LoxBerry::LoxoneTemplateBuilder->VirtualInUdp( Title => "U", Address => "1.2.3.4", Port => 7777 );
	$VI->VirtualInUdpCmd( Title => "udpcmd", Check => '\iudp=\i\v' );
	like( $VI->htmltable, qr/udpcmd/, 'UDP command in table' );

	my $VO = LoxBerry::LoxoneTemplateBuilder->VirtualOut( Title => "O", Address => "http://x" );
	$VO->VirtualOutCmd( Title => "outcmd", CmdOnHTTP => "/on" );
	like( $VO->htmltable, qr/outcmd/, 'output command in table' );

	my $VH = LoxBerry::LoxoneTemplateBuilder->VirtualInHttp( Title => "H" );
	$VH->VirtualInHttpCmd( Title => "httpcmd" );
	like( $VH->htmltable, qr/httpcmd/, 'HTTP command in table' );
};

subtest 'escaping' => sub {
	my $VI = LoxBerry::LoxoneTemplateBuilder->VirtualInUdp( Title => 'a&b "c"' );
	$VI->VirtualInUdpCmd( Title => '<x>', Check => '\i"k":\i\v' );
	my $xml = $VI->output;
	like( $xml, qr/Title="a&amp;b &quot;c&quot;"/, 'title escaped' );
	like( $xml, qr/Check="\\i&quot;k&quot;:\\i\\v"/, 'check escaped' );
};

subtest 'umlauts: valid XML, as decoded string and as UTF-8 bytes' => sub {
	my $chars = "K\x{FC}che 21\x{B0} \x{20AC}";
	my $bytes = $chars;
	utf8::encode($bytes);
	my $expected = 'K&#xFC;che 21&#xB0; &#x20AC;';
	for ( [ 'decoded', $chars ], [ 'bytes', $bytes ] ) {
		my ($name, $text) = @$_;
		for my $type ( qw(VirtualInHttp VirtualInUdp VirtualOut) ) {
			my $obj = LoxBerry::LoxoneTemplateBuilder->$type( Title => $text, Comment => $text );
			my $cmd = $type . 'Cmd';
			$obj->$cmd( Title => $text, Comment => $text );
			my $xml = $obj->output;
			is( attr($xml, $type, 'Title'), $expected, "$type: title ($name)" );
			is( attr($xml, $cmd, 'Title'), $expected, "$type: command title ($name)" );
			is( attr($xml, $cmd, 'Comment'), $expected, "$type: command comment ($name)" );
			like( $obj->htmltable, qr/\Q$expected\E/, "$type: htmltable ($name)" );
		}
		is( $text, $name eq 'bytes' ? $bytes : $chars, "text of the caller is unchanged ($name)" );
	}
	my $VI = LoxBerry::LoxoneTemplateBuilder->VirtualInUdp( Title => "K\xFCche" );
	is( attr($VI->output, 'VirtualInUdp', 'Title'), 'K&#xFC;che', 'Latin-1 bytes' );
	$VI = LoxBerry::LoxoneTemplateBuilder->VirtualInUdp( Title => q{<a> & "b" 'c'} );
	is( attr($VI->output, 'VirtualInUdp', 'Title'), '&lt;a&gt; &amp; &quot;b&quot; &#39;c&#39;', 'ASCII as before' );
};

done_testing();
