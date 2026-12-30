#!/usr/bin/env perl
# Mail server page and the old smtptest.cgi: form data must not reach a shell
# and must not add lines to the mail configuration.
# The real CGIs run in a throwaway LBHOMEDIR with stand-ins for sudo and mailx.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use URI::Escape qw(uri_escape);

my $root = abs_path("$FindBin::Bin/../../..");
my $home = tempdir(CLEANUP => 1);
my $maillog = "$home/mailx.log";
my $canary = "$home/canary";
my $msmtprc = "$home/system/msmtp/msmtprc";
my $mailjson = "$home/config/system/mail.json";

make_path(map { "$home/$_" } 'config/system', 'data/system', 'log/system_tmpfs', 'fakebin', 'system/msmtp');
symlink("$root/$_", "$home/$_") or die $! for 'templates', 'libs', 'webfrontend';

sub spew { my ($file, $content) = @_; open(my $fh, '>', $file) or die "$file: $!"; print $fh $content; close $fh; }
sub slurp { my ($file) = @_; open(my $fh, '<', $file) or return ''; local $/; return <$fh> // ''; }

spew("$home/config/system/general.json", slurp("$root/config/system/general.json.default"));
spew("$home/config/system/general.cfg", "[BASE]\nLANG=en\nVERSION=4.0.0.0\n");
spew("$home/fakebin/sudo", "#!/bin/sh\nexit 0\n");
# Arguments, the mail and the configuration in use; the answer contains markup
spew("$home/fakebin/mailx", "#!/bin/sh\n{ printf 'arg=%s\\n' \"\$@\"; echo \"mail=\$(cat)\"; cat '$msmtprc' 2>/dev/null; } >> '$maillog'\necho 'server: <u>250 ok</u>' >&2\n");
chmod 0755, "$home/fakebin/sudo", "$home/fakebin/mailx";
# LoxBerry knows mailx by its full path
spew("$home/Mailx.pm", "package Mailx; use LoxBerry::System; { no warnings 'redefine'; my \$orig = \\&LoxBerry::System::get_binaries;"
	. " *LoxBerry::System::get_binaries = sub { my \$bins = \$orig->(\@_); \$bins->{MAIL} = '$home/fakebin/mailx'; return \$bins; }; } 1;\n");

my %form = (email_from => 'box@example.org', email => 'me+box@example.org', smtpserver => 'mail.example.org', smtpport => 587,
	smtpauth => 1, smtpcrypt => 1, smtpuser => 'user', smtppass => 'p$w "x" #1');

# POST request to a CGI, returns the page
sub post {
	my ($cgi, %param) = @_;
	unlink $maillog, $canary;
	spew($msmtprc, "host previous\n");
	spew($mailjson, '{"SMTP":{"ACTIVATE_MAIL":1,"EMAIL":"previous@example.org"}}');
	my $body = join('&', map { "$_=" . uri_escape($param{$_}) } sort keys %param);
	spew("$home/body", $body);
	local %ENV = (%ENV, LBHOMEDIR => $home, PERL5LIB => "$root/libs/perllib:$home", PATH => "$home/fakebin:$ENV{PATH}",
		REQUEST_METHOD => 'POST', CONTENT_TYPE => 'application/x-www-form-urlencoded', CONTENT_LENGTH => length($body));
	open(my $page, '-|', "$^X -MMailx '$root/webfrontend/htmlauth/system/$cgi' <'$home/body' 2>'$home/stderr.log'") or die $!;
	local $/;
	return <$page> // '';
}

my @requests = (
	['test mail', 'mailserver.cgi', action => 'testmail'],
	['save', 'mailserver.cgi', action => 'setmailcfg', activate_mail => 1],
	['old test page', 'tools/smtptest.cgi'],
);

for (@requests) {
	my ($name, $cgi, @action) = @$_;
	my $page = post($cgi, %form, @action);
	my $log = slurp($maillog);
	like($log, qr/^arg=-v\narg=me\+box\@example\.org\nmail=This is a test from your LoxBerry/m, "$name: mail is sent to the recipient");
	my $sender = $cgi =~ m{^tools/} ? $form{email} : $form{email_from};
	like($log, qr/^arg=From: \S+ <\Q$sender\E>$/m, "$name: sender");
	like($log, qr/^arg=Content-Type: text\/plain; charset="?UTF-8"?$/m, "$name: content type");
	unlike($page, qr/<u>/, "$name: answer of the mail server is not shown as HTML");
	like($page, qr/server: &lt;u&gt;250 ok/, "$name: answer is shown") if $name ne 'save';
	next if $cgi =~ m{^tools/};
	like($log, qr/^from box\@example\.org\nhost mail\.example\.org\nport 587\nauth on\nuser user\npassword p\$w "x" #1\ntls on\n/m, "$name: configuration as before");
	is(slurp($msmtprc) =~ /^host previous$/m ? 1 : 0, $name eq 'save' ? 0 : 1, "$name: configuration afterwards");
}
like(post('mailserver.cgi', %form, action => 'setmailcfg', activate_mail => 1), qr/"error":0/, 'save: answer');
like(slurp("$home/system/msmtp/aliases"), qr/^root: me\+box\@example\.org$/m, 'save: aliases');

for my $good ('a.b-c_d@sub.example.org', "o'neil\@example.org", 'müller@example.org', 'root@loxberry') {
	post('mailserver.cgi', %form, email => $good, action => 'testmail');
	like(slurp($maillog), qr/^arg=\Q$good\E$/m, "recipient $good");
}

# Several recipients separated by commas work as before: one argument per address
for my $list ('a@example.org,b@example.org', 'a@example.org, b@example.org', ' a@example.org , b@example.org,') {
	post('mailserver.cgi', %form, email => $list, action => 'testmail');
	like(slurp($maillog), qr/^arg=-v\narg=a\@example\.org\narg=b\@example\.org\nmail=/m, "recipient list '$list'");
	like(post('mailserver.cgi', %form, email => $list, action => 'setmailcfg', activate_mail => 1), qr/"error":0/, "save list '$list'");
	like(slurp("$home/system/msmtp/aliases"), qr/^root: \Q$list\E$/m, "aliases keep the list '$list'");
}

for (@requests) {
	my ($name, $cgi, @action) = @$_;
	my @bad = (
		[email => "a\@example.org; touch $canary"], [email => "\$(touch\${IFS}$canary)\@example.org"], [email => '-f@example.org'],
		[email => '|cat@example.org'], [email => 'dir/file@example.org'], [email => "a\@example.org\nhost other"], [email => ''],
		[email => 'a@example.org b@example.org'], [email => ','],
		[email => "a\@example.org,\n b\@example.org"], [email => "a\@example.org, b\@example.org; touch $canary"],
		[email => 'a@example.org,-f@example.org'], [email => 'a@example.org, |cat@example.org'], [email => 'a@example.org;b@example.org'],
		[email => 'Name <a@example.org>'], [smtpport => "25\nhost other"], [smtpserver => "mail\nhost other"],
		[smtpuser => "user\nhost other"], [smtppass => "pass\r\nhost other"],
	);
	push @bad, [email_from => 'a@example.org,b@example.org'], [email_from => "\"\$(touch $canary)\"\@example.org"], [email_from => "a\@example.org\nhost other"] if $cgi !~ m{^tools/};
	for (@bad) {
		my ($field, $value) = @$_;
		(my $shown = "$name, $field '$value'") =~ s/\Q$home\E//g;
		$shown =~ s/\s+/ /g;
		post($cgi, %form, @action, $field => $value);
		ok(!-e $canary, "$shown: nothing is executed");
		is(slurp($maillog), '', "$shown: no mail is sent");
		is(slurp($msmtprc), "host previous\n", "$shown: configuration is unchanged");
		like(slurp($mailjson), qr/previous\@example\.org/, "$shown: settings are unchanged");
	}
}

done_testing();
