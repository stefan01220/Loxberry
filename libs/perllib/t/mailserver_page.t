#!/usr/bin/env perl
# mailserver.cgi: the optional host name for EHLO in the msmtp configuration
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON;
use URI::Escape;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );
make_path( map { "$home/$_" } qw(bin config/system data/system log/system_tmpfs system/msmtp) );
symlink( "$repo/templates", "$home/templates" ) or die "symlink: $!";
$ENV{LBHOMEDIR} = $home;
my $msmtprc = "$home/system/msmtp/msmtprc";

sub write_file
{
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

sub read_file
{
	open( my $fh, '<', $_[0] ) or return '';
	local $/;
	return <$fh>;
}

write_file( "$home/config/system/general.json", '{"Base":{"Lang":"en","Version":"4.0.1.7"},"Network":{"Friendlyname":"Test"}}' );

# Every SecurePIN is right. "setmail enable" keeps a copy of the configuration that is
# used for the mail, because the test mail restores the old one afterwards.
write_file( "$home/bin/sudo", "#!/bin/sh\n[ \"\$2\" = enable ] && cp '$msmtprc' '$home/used'\nexit 0\n" );
chmod 0755, "$home/bin/sudo";
$ENV{PATH} = "$home/bin:$ENV{PATH}";

my %form = ( activate_mail => 1, email_from => 'from@example.org', email => 'to@example.org',
	smtpserver => '127.0.0.1', smtpport => 1 );

# Returns the body of the answer
sub post
{
	my (%param) = @_;
	unlink "$home/used";
	local $ENV{REQUEST_METHOD} = 'GET';
	local $ENV{QUERY_STRING}   = join( '&', map { "$_=" . uri_escape( $param{$_} ) } sort keys %param );
	my $out = qx("$^X" -I "$repo/libs/perllib" "$repo/webfrontend/htmlauth/system/mailserver.cgi" 2>"$home/stderr");
	return ( split( /\r?\n\r?\n/, $out, 2 ) )[1] // '';
}
sub save { return decode_json( post( %form, action => 'setmailcfg', @_ ) ); }
sub domains { return join( ',', read_file( $_[0] ) =~ /^domain (.*)$/mg ); }

# Without a host name nothing changes
is( save()->{error}, 0, 'saved without the field' );
my $without = read_file($msmtprc);
like( $without, qr/^host 127\.0\.0\.1$/m, 'configuration is written' );
unlike( $without, qr/^domain/m, 'no domain line' );
is( save( smtpdomain => ' ' )->{error}, 0, 'saved with an empty field' );
is( read_file($msmtprc), $without, 'same configuration as without the field' );

# With a host name
for my $name (qw( loxberry.example.com loxberry LB-1.example.com 192.168.1.5 )) {
	is( save( smtpdomain => $name )->{error}, 0, "$name: saved" );
	is( domains($msmtprc), $name, "$name: in the configuration" );
}
is( save( smtpdomain => " loxberry.example.com\n" )->{error}, 0, 'spaces around the name: saved' );
is( domains($msmtprc), 'loxberry.example.com', 'spaces around the name: removed' );
is( decode_json( post( action => 'getmailcfg', secpin => '1' ) )->{SMTP}{DOMAIN}, 'loxberry.example.com', 'the form gets the name' );

# Invalid names: refused, the configuration stays as it is
my $before = read_file($msmtprc);
for my $name ( 'lox berry', "a.example.com\nhost b.example.com", 'a..example.com', '-a.example.com', 'a_b', 'example.com.',
	"b\xc3\xbcro.example.com", 'a' x 64, join( '.', ('abcdefghi') x 26 ) ) {
	( my $label = substr( $name, 0, 40 ) ) =~ s/[^ -~]/?/g;
	like( save( smtpdomain => $name )->{message}, qr/EHLO host name is invalid/, "'$label': refused" );
	is( read_file($msmtprc), $before, "'$label': configuration unchanged" );
}

# Test mail: uses the name from the form, not the saved one
post( %form, action => 'testmail', smtpdomain => 'test.example.com' );
is( domains("$home/used"), 'test.example.com', 'test mail uses the name' );
is( read_file($msmtprc), $before, 'test mail restores the configuration' );
like( post( %form, action => 'testmail', smtpdomain => 'lox berry' ), qr/host name is invalid/, 'test mail: error message' );
ok( !-e "$home/used", 'test mail: nothing is sent with an invalid name' );

# Email disabled: the name does not matter
is( save( activate_mail => 0, smtpdomain => 'lox berry' )->{error}, 0, 'email disabled' );
ok( !-e $msmtprc, 'configuration is deleted' );

done_testing();
