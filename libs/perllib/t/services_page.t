#!/usr/bin/env perl
# LoxBerry Services (services.php, sbin/setserial): FTP, SSDP and serial interface
use strict;
use warnings;
use Test::More;
use Cwd qw(abs_path);
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path remove_tree);
use File::Temp qw(tempdir);
use JSON;

my $repo = abs_path("$FindBin::Bin/../../..");
my $home = abs_path( tempdir( CLEANUP => 1 ) );

make_path( map { "$home/$_" } qw(config/system data/system log/system_tmpfs templates bin sbin php stubs
	webfrontend/htmlauth/system webfrontend/html/system system/apache2/sites-available) );
symlink( "$repo/templates/system", "$home/templates/system" ) or die "templates/system: $!";
put( 'system/apache2/sites-available/000-default.conf', "<VirtualHost *:80>\n</VirtualHost>\n" );
put( 'data/system/plugindatabase.json', '{"plugins":{}}' );
put( 'php/lb.ini', "include_path=$repo/libs/phplib\ndisplay_errors=0\nlog_errors=0\n" );

# Page and script run against the boot files of this test, never against /boot
my $page = slurp("$repo/webfrontend/htmlauth/system/services.php");
$page =~ s{(["'\s])/boot/}{$1$home/boot/}g;
put( 'webfrontend/htmlauth/system/services.php', $page );
my $setserial = slurp("$repo/sbin/setserial");
$setserial =~ s{([\s=])/boot(?=[/\s])}{$1$home/boot}g;
script( 'sbin/setserial', $setserial );
unlike( $page . $setserial, qr{(?<!\Q$home\E)/boot/(?:firmware/)?(?:config|cmdline)}, 'no path to the real boot files' ) or BAIL_OUT('paths changed');

script( 'bin/showpitype', "#!/bin/sh\ncat $home/pitype\n" );
script( 'stubs/id', "#!/bin/sh\necho 0\n" );
# sudo only writes a log. Real: setserial of this test. FTP server: state in the file ftp.
script( 'stubs/sudo', <<"X" );
#!/bin/sh
case "\$*" in
*"systemctl show"*vsftpd*) if [ -e $home/ftp ]; then echo UnitFileState=enabled; echo ActiveState=active; else echo UnitFileState=disabled; echo ActiveState=inactive; fi; exit ;;
esac
echo "\$*" | sed "s#$home/sbin/##" >> $home/calls
case "\$*" in
*start\\ vsftpd*) touch $home/ftp ;;
*stop\\ vsftpd*) rm -f $home/ftp ;;
*sbin/setserial*) exec "\$@" ;;
esac
X

sub put {
	my ( $file, $content ) = @_;
	open( my $fh, '>', "$home/$file" ) or die "$file: $!";
	print $fh $content;
	close($fh);
}

sub script {
	my ( $file, $content ) = @_;
	put( $file, $content );
	chmod( 0755, "$home/$file" );
}

sub slurp {
	my ($file) = @_;
	open( my $fh, '<', $file ) or return '';
	local $/;
	return scalar(<$fh>) // '';
}

# Boot files in $dir (boot or boot/firmware), FTP server on, SSDP on or off
sub setup {
	my (%o) = @_;
	remove_tree("$home/boot");
	make_path("$home/boot/firmware");
	$o{dir} //= 'boot/firmware';
	put( "$o{dir}/config.txt",  $o{config}  // "arm_64bit=1\n" );
	put( "$o{dir}/cmdline.txt", $o{cmdline} // "root=PARTUUID=1 rootwait\n" );
	put( 'pitype', ( $o{pitype} // 'type_4' ) . "\n" );
	put( 'ftp', '' );
	my $json = decode_json( slurp("$repo/config/system/general.json.default") );
	$json->{Ssdp}->{Disabled} = $o{ssdpoff} ? JSON::true : JSON::false;
	put( 'config/system/general.json', encode_json($json) );
	unlink "$home/calls";
}

# Opens the page or sends the form, returns the page
sub request {
	my ( $load, $post ) = @_;
	my $vars = "\$_GET = ['load' => '$load']; \$_SERVER['HTTP_HOST'] = 'loxberry'; \$_SERVER['SERVER_PORT'] = 80;";
	$vars .= " \$_POST = [" . join( ',', map { "'$_' => '$post->{$_}'" } sort keys %$post ) . '];' if ($post);
	put( 'php/vars.php', "<?php $vars\n" );
	local $ENV{LBHOMEDIR}        = $home;
	local $ENV{LBSBIN}           = "$home/bin";
	local $ENV{PATH}             = "$home/stubs:$ENV{PATH}";
	local $ENV{PHP_INI_SCAN_DIR} = ":$home/php";
	my $out = qx(php -d auto_prepend_file="$home/php/vars.php" "$home/webfrontend/htmlauth/system/services.php" 2>"$home/stderr");
	is( $?, 0, 'page runs' ) or diag( $out . slurp("$home/stderr") );
	return $out;
}

# Sends the form as it is on the page, with changed checkboxes
sub save {
	my ( $load, %change ) = @_;
	my $html = request($load);
	my %post;
	while ( $html =~ /<input ([^>]*)>/g ) {
		my $attr = $1;
		my ($name) = $attr =~ /\bname="([^"]*)"/ or next;
		my ($value) = $attr =~ /\bvalue="([^"]*)"/;
		my $checked = $attr =~ /checked=/;
		$checked = $change{$name} if ( exists $change{$name} );
		next if ( $attr =~ /type="checkbox"/ && !$checked );
		$post{$name} = $value // '';
	}
	ok( $post{saveformdata}, 'form found' );
	request( $load, \%post );
	return slurp("$home/calls");
}

# --- FTP server ---
setup();
is( save(1), '', 'web server page saved without a change: nothing is switched' );
ok( -e "$home/ftp", 'web server page saved: FTP server still runs' );
setup();
like( save( 3, ftpenabled => 0 ), qr/stop vsftpd/, 'FTP server can be switched off' );
ok( !-e "$home/ftp", 'FTP server is off' );
unlink "$home/calls";
like( save( 3, ftpenabled => 1 ), qr/start vsftpd/, 'FTP server can be switched on' );

# --- SSDP ---
setup();
like( save( 3, ssdpenabled => 0 ), qr/^serviceshelper ssdpd stop$/m, 'SSDP off: service is stopped' );
setup( ssdpoff => 1 );
like( save( 3, ssdpenabled => 1 ), qr/^serviceshelper ssdpd restart$/m, 'SSDP on: service is started' );
foreach my $off ( 0, 1 ) {
	setup( ssdpoff => $off );
	is( save(3), '', 'options saved without a change: nothing is called, SSDP ' . ( $off ? 'off' : 'on' ) );
}

# --- Serial interface ---
foreach my $dir ( 'boot/firmware', 'boot' ) {
	setup( dir => $dir, config => "arm_64bit=1\n#enable_uart=0" );
	save( 3, serialenabled => 1 );
	like( slurp("$home/$dir/config.txt"), qr/^arm_64bit=1\nenable_uart=1\n?$/, "$dir: serial interface on" );
	ok( request(3) =~ /id="serialenabled"[^>]*checked=/, "$dir: page shows it as on" );
	save( 3, serialenabled => 0 );
	like( slurp("$home/$dir/config.txt"), qr/^arm_64bit=1\nenable_uart=0\n?$/, "$dir: serial interface off" );
	setup( dir => $dir, config => 'arm_64bit=1' );
	save( 3, consoleenabled => 1 );
	is( slurp("$home/$dir/config.txt"), "arm_64bit=1\nenable_uart=1\n", "$dir: new entry on its own line" );
	like( slurp("$home/$dir/cmdline.txt"), qr/^console=(?:serial0|ttyAMA0),115200 root=PARTUUID=1 rootwait$/, "$dir: serial console on" );
	ok( request(3) =~ /id="consoleenabled"[^>]*checked=/, "$dir: page shows the console as on" );
	save( 3, consoleenabled => 0 );
	is( slurp("$home/$dir/cmdline.txt"), "root=PARTUUID=1 rootwait\n", "$dir: serial console off" );
}
# Console in cmdline.txt without enable_uart, e.g. on boards that do not need it
my %console = ( config => "arm_64bit=1\n", cmdline => "console=serial0,115200 root=PARTUUID=1 rootwait\n" );
setup(%console);
is( save(3), '', 'console without enable_uart, saved without a change: nothing is called' );
setup(%console);
is( save( 3, ssdpenabled => 0 ), "serviceshelper ssdpd stop\n", 'console without enable_uart, only SSDP changed: boot files are not changed' );
setup(%console);
save( 3, consoleenabled => 0 );
is( slurp("$home/boot/firmware/cmdline.txt"), "root=PARTUUID=1 rootwait\n", 'console without enable_uart: console off' );
is( slurp("$home/boot/firmware/config.txt"), "arm_64bit=1\n", 'console without enable_uart: config.txt is not changed' );
for my $case (
	[ 'ttyS0',                 'console=ttyS0,115200 console=tty1 root=PARTUUID=1 rootwait' ],
	[ 'without a speed',       'console=serial0 console=tty1 root=PARTUUID=1 rootwait' ],
	[ 'with parity and bits',  'console=serial0,115200n8 console=tty1 root=PARTUUID=1 rootwait' ],
	[ 'at the end',            'console=tty1 root=PARTUUID=1 rootwait console=ttyS0,115200' ],
	[ 'two in a row',          'console=serial0,115200 console=ttyS0,115200 console=tty1 root=PARTUUID=1 rootwait' ],
	[ 'two in the middle',     'console=tty1 console=ttyAMA0,115200 console=ttyS0,115200 root=PARTUUID=1 rootwait' ],
) {
	my ( $name, $cmdline ) = @$case;
	setup( config => "arm_64bit=1\n", cmdline => "$cmdline\n" );
	ok( request(3) =~ /id="consoleenabled"[^>]*checked=/, "console $name: page shows it as on" );
	save( 3, consoleenabled => 0 );
	is( slurp("$home/boot/firmware/cmdline.txt"), "console=tty1 root=PARTUUID=1 rootwait\n", "console $name: off, the rest is kept" );
	ok( request(3) !~ /id="consoleenabled"[^>]*checked=/, "console $name: page shows it as off" );
}
setup(%console);
save( 3, serialenabled => 1 );
like( slurp("$home/boot/firmware/config.txt"), qr/^enable_uart=1$/m, 'console without enable_uart: serial interface on' );

setup();
put( 'boot/config.txt', "DO NOT EDIT THIS FILE\n" );
save( 3, serialenabled => 1 );
is( slurp("$home/boot/config.txt"), "DO NOT EDIT THIS FILE\n", 'both files: /boot is not changed' );
like( slurp("$home/boot/firmware/config.txt"), qr/^enable_uart=1$/m, 'both files: /boot/firmware is changed' );

# --- Not a Raspberry Pi ---
setup( pitype => 'nopi' );
remove_tree("$home/boot/firmware");
ok( request(3) =~ /#FF8080/, 'no Raspberry: hint is shown' );
save( 3, serialenabled => 1 );
is( join( ',', glob("$home/boot/*") ), '', 'no Raspberry: no boot files are created' );
setup();
ok( request(3) !~ /#FF8080/, 'Raspberry: no hint' );

done_testing();
