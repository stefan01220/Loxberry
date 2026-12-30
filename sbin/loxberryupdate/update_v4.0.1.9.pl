#!/usr/bin/perl

# Input parameters from loxberryupdate.pl:
# 	release: the final version update is going to (not the version of the script)
#   logfilename: The filename of LoxBerry::Log where the script can append
#   updatedir: The directory where the update resides
#   cron: If 1, the update was triggered automatically by cron

use LoxBerry::Update;
use LoxBerry::System;
use LoxBerry::JSON;

init();

# apache2ctl lives in sbin - not every caller has it in PATH
$ENV{PATH} = '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin';

# ---------------------------------------------------------------------------
# PHP upload limits for the web interface (#1619)
#
# PHP's defaults from php.ini-production (upload_max_filesize 2M, post_max_size
# 8M) applied - larger uploads of plugins arrived empty. system/php/
# loxberry-apache.ini (linked as conf.d/20-loxberry-apache.ini, read after
# php.ini) now sets 64M / 72M. system/ is excluded from rsync, so the file is
# copied explicitly. mod_php reads its ini files only when Apache (re)loads.
# ---------------------------------------------------------------------------
LOGINF "Raising the PHP upload limits of the web interface (upload_max_filesize 64M, post_max_size 72M)...";
copy_to_loxberry('/system/php/loxberry-apache.ini');

if ( system("systemctl is-active --quiet apache2.service") != 0 ) {
	LOGINF "Apache is not running - the new limits apply with its next start.";
} else {
	my ($cexitcode) = execute( command => "apache2ctl configtest 2>&1", log => $log );
	if ( $cexitcode != 0 ) {
		LOGWARN "Apache configtest failed - Apache is not reloaded, the new limits apply after its next restart.";
	} else {
		# A graceful reload does not cut off the request of an update started from the WebUI
		execute( command => "systemctl reload apache2.service", log => $log, ignoreerrors => 1 );
		sleep(2);
		if ( system("systemctl is-active --quiet apache2.service") == 0 ) {
			LOGOK "Apache reloaded - the new PHP upload limits are active.";
		} else {
			LOGERR "Apache is not running after the reload - starting it again...";
			execute( command => "systemctl restart apache2.service", log => $log, ignoreerrors => 1 );
			$errors++;
		}
	}
}

# ---------------------------------------------------------------------------
# Apache status pages readable through the Remote Support tunnel (#1651)
#
# Same cause as the password bypass fixed in 4.0.1.7.1: "Require local" also
# matches when client and server address are the same, and cloudflared
# connects to the LAN address of the LoxBerry itself. /server-status (with
# ExtendedStatus On) was readable through the tunnel without a password.
# Only the loopback addresses may read it now. server-info and ldap-status
# are not enabled by default but get the same change. system/ is excluded
# from rsync, so the files are edited in place.
#
# Apache must never be left in a worse state: every port is checked before and
# after the reload, and the previous files are restored if anything got worse.
# ---------------------------------------------------------------------------
LOGINF "Restricting the Apache status pages to the LoxBerry itself (Remote Support)...";
$errors += fix_apache_status_confs(
	map { "$lbhomedir/system/apache2/mods-available/$_" } qw( status.conf info.conf ldap.conf )
);

# ---------------------------------------------------------------------------
# Backup schedule "every n weeks" saved before 4.0.0.15 (#1594)
#
# Up to 4.0.0.14 ajax-backup.cgi put a shell test in front of the command in
# /etc/cron.d/lbclonesd. It never worked (an unescaped % ends a crontab
# command, bash syntax under dash), and the fix for #1543 only applies when
# the schedule is saved again - old schedules kept never running. Remove the
# test from the line and take its anchor date (--date=YYYYMMDD) as
# Schedule.Since, so the schedule keeps its rhythm instead of running weekly.
# ---------------------------------------------------------------------------
LOGINF "Checking the backup schedule for the old 'every n weeks' crontab line...";
{
	my $cronfile = '/etc/cron.d/lbclonesd';
	my @lines;
	if ( open( my $in, '<', $cronfile ) ) {
		@lines = <$in>;
		close($in);
	}
	my $anchor;
	my $changed = 0;
	foreach (@lines) {
		next if ( !/clone_sd_cron\.pl/ or !/\[\[/ );
		($anchor) = /--date=(\d{8})/ if ( !$anchor );
		$changed++ if ( s/\bloxberry\s+\[\[.*?\]\]\s*&&\s*/loxberry / );
	}
	if ( !$changed ) {
		LOGOK "No old backup schedule found - nothing to do.";
	} elsif ( open( my $out, '>', $cronfile ) ) {
		print $out @lines;
		close($out);
		LOGOK "Old shell test removed from $cronfile - the scheduled backup runs again.";
		if ($anchor) {
			my $since = substr( $anchor, 0, 4 ) . '-' . substr( $anchor, 4, 2 ) . '-' . substr( $anchor, 6, 2 );
			my $sobj = LoxBerry::JSON->new();
			my $scfg = $sobj->open( filename => "$lbsconfigdir/general.json", lockexclusive => 1 );
			if ( $scfg and !$scfg->{Backup}->{Schedule}->{Since} ) {
				$scfg->{Backup}->{Schedule}->{Since} = $since;
				$sobj->write();
				LOGOK "Backup schedule anchor date set to $since.";
			}
			undef $sobj;
		}
	} else {
		LOGERR "Could not write $cronfile: $! - please save the backup schedule again in the web interface.";
		$errors++;
	}
}

# ---------------------------------------------------------------------------
# Network shares: autofs map into /etc
#
# /etc/auto.smb and the entry in /etc/auto.master.d were links into the
# LoxBerry folder. Both are replaced by files in /etc, taken from this release.
# ---------------------------------------------------------------------------
LOGINF "Installing the autofs map of the network shares into /etc...";
{
	my $release = "$updatedir/system/autofs/auto.smb";
	my $old = "$lbhomedir/system/autofs/auto.smb";
	if ( -e $old and system( "cmp", "-s", $old, $release ) != 0 ) {
		LOGINF "$old differs from the release. It is not used any more - changes made by hand in it have no effect now.";
	}
	my ($acode) = execute( command => "$lbhomedir/sbin/installautofs.sh $release 2>&1", log => $log );
	if ( $acode != 0 ) {
		LOGERR "Could not install the autofs map (exit code $acode).";
		$errors++;
	} else {
		# Shares in use stay mounted
		execute( command => "systemctl try-restart autofs.service", log => $log, ignoreerrors => 1 );
		LOGOK "autofs map installed.";
	}
}

# ---------------------------------------------------------------------------
# Network shares: additional mount options per server (#1609)
#
# The new autofs map (installed into /etc above) reads the options from
# system/samba/mountoptions/<server>. system/ is excluded from rsync, so the
# folder is created here.
# ---------------------------------------------------------------------------
LOGINF "Creating the folder for additional mount options of the network shares...";
execute( command => "mkdir -p $lbhomedir/system/samba/mountoptions", log => $log );
execute( command => "chown loxberry:loxberry $lbhomedir/system/samba/mountoptions", log => $log );
LOGINF "If you added mount options to auto.smb by hand, please set them in the web interface (Network Shares).";

# ---------------------------------------------------------------------------
# Keep the /dev/shm files of user loxberry (#1608)
#
# loxberry is a normal user for logind (uid >= 1000). With RemoveIPC=yes
# (systemd default) logind deletes all files of loxberry in /dev/shm when its
# last login session ends. During boot that happens when the short su session
# for createconfig.pl has ended and the daemons have not started yet - files
# that cron.reboot scripts of plugins had created by then were lost. The
# setting matters at boot, so logind is not restarted now: it applies from the
# next boot on. The installers write the same file.
# ---------------------------------------------------------------------------
LOGINF "Setting RemoveIPC=no for systemd-logind, so files of user loxberry in /dev/shm are kept...";
{
	my $dropindir = '/etc/systemd/logind.conf.d';
	my $dropin    = "$dropindir/50-loxberry.conf";
	my $content   = "# Installed by LoxBerry - keep /dev/shm files of user loxberry (#1608)\n[Login]\nRemoveIPC=no\n";
	mkdir $dropindir if ( !-d $dropindir );
	my $fh;
	if ( open( $fh, '>', $dropin ) ) {
		print $fh $content;
		close($fh);
		chmod 0644, $dropin;
		LOGOK "$dropin written - active after the next reboot.";
	} else {
		LOGWARN "Could not write $dropin: $! - files of user loxberry in /dev/shm may still be removed during boot.";
	}
}

# ---------------------------------------------------------------------------
# Keep /etc/hosts up to date with dhcpcd too (#1661)
#
# sethosts.sh is linked into the hooks of dhclient. Debian 14 has no dhclient
# (isc-dhcp-client) any more, ifupdown uses dhcpcd there. dhcpcd has only one
# file for own hooks, so an existing one is left alone. Without dhcpcd the
# link is never used.
# ---------------------------------------------------------------------------
LOGINF "Linking sethosts.sh for the DHCP client dhcpcd...";
{
	my $hook   = '/etc/dhcpcd.exit-hook';
	my $target = "$lbhomedir/sbin/sethosts.sh";
	if ( -l $hook and readlink($hook) eq $target ) {
		LOGOK "$hook already points to $target.";
	} elsif ( -e $hook or -l $hook ) {
		LOGWARN "$hook already exists and is left unchanged - /etc/hosts may keep an old address when dhcpcd gets a new one.";
	} elsif ( symlink( $target, $hook ) ) {
		LOGOK "Symlink $hook created.";
	} else {
		LOGWARN "Could not create the symlink $hook: $!";
	}
}

# ---------------------------------------------------------------------------
# Watchdog: the Logging setting also controls the daemon's verbosity (#1596)
#
# The installers and update_v1.4 always started the watchdog daemon with -v
# (/etc/default/watchdog). It writes status lines every few seconds to
# log/system/watchdog.log on the SD card, whatever the Logging setting says.
# services_watchdog.cgi now switches -v with the setting; apply the stored
# setting once. sbin/serviceshelper is already updated by the rsync.
# ---------------------------------------------------------------------------
if ( -e "/etc/default/watchdog" ) {
	LOGINF "Applying the Watchdog logging setting to the verbosity of the watchdog daemon...";
	my $wdcfg = LoxBerry::JSON->new()->open( filename => "$lbsconfigdir/general.json", readonly => 1 );
	my $wdlogging = ( $wdcfg && $wdcfg->{Watchdog} && is_enabled( $wdcfg->{Watchdog}->{Logging} ) ) ? 1 : 0;
	my ($wdexitcode) = execute( command => "$lbhomedir/sbin/serviceshelper watchdog_logging $wdlogging", log => $log, ignoreerrors => 1 );
	if ( $wdexitcode != 0 ) {
		LOGWARN "Could not change /etc/default/watchdog (exit code $wdexitcode) - saving the Watchdog settings in the web interface does it again.";
	} elsif ( system("systemctl is-active --quiet watchdog.service") != 0 ) {
		LOGOK "Watchdog verbosity set (" . ( $wdlogging ? "on" : "off" ) . ") - the watchdog is not running, it applies with its next start.";
	} else {
		my ($wdrestartcode) = execute( command => "systemctl restart watchdog.service", log => $log, ignoreerrors => 1 );
		if ( $wdrestartcode != 0 or system("systemctl is-active --quiet watchdog.service") != 0 ) {
			# Debian's OnFailure=wd_keepalive can cancel the start job of a restart
			LOGWARN "Watchdog restart failed - starting it explicitly...";
			execute( command => "systemctl start watchdog.service", log => $log, ignoreerrors => 1 );
		}
		LOGOK "Watchdog verbosity set (" . ( $wdlogging ? "on" : "off" ) . ") and watchdog restarted.";
	}
} else {
	LOGINF "No /etc/default/watchdog - watchdog not installed, nothing to do.";
}

# ---------------------------------------------------------------------------
# Rewrite loxberry.pth on every boot (#1661)
#
# The file belongs to one Python minor version: after a distro upgrade
# "from loxberry import system" fails. system/daemons/system/ is excluded from
# rsync, so the boot script is copied explicitly. It also runs once now, for
# boxes that were upgraded already.
# ---------------------------------------------------------------------------
LOGINF "Installing the 01-pythonpth daemon script...";
copy_to_loxberry('/system/daemons/system/01-pythonpth');
execute( command => "chmod +x $lbhomedir/system/daemons/system/01-pythonpth", log => $log );
execute( command => "dos2unix $lbhomedir/system/daemons/system/01-pythonpth", log => $log, ignoreerrors => 1 );
my ($pthexitcode) = execute( command => "LBHOMEDIR=$lbhomedir $lbhomedir/system/daemons/system/01-pythonpth", log => $log, ignoreerrors => 1 );
if ( $pthexitcode != 0 ) {
	LOGWARN "Could not write loxberry.pth now (exit code $pthexitcode) - the next reboot tries again.";
}

# ---------------------------------------------------------------------------
# Python packages the Python libraries (libs/pythonlib) need
#
# python3-requests was only in packages13.txt. Without it mshttp_call(),
# get_ftpport() and the CloudDNS lookup return nothing on Debian 11 and 12.
# python3-paho-mqtt came with update_v4.0.1.0.pl, but was missing in the lists
# of Debian 11 and 12 as well. Only Python plugins need them, so a failed
# installation is a warning and does not make the whole update fail.
# ---------------------------------------------------------------------------
LOGINF "Checking the Python packages of the LoxBerry Python libraries...";
{
	my %pypackages = ( 'requests' => 'python3-requests', 'paho.mqtt.client' => 'python3-paho-mqtt' );
	# -I: ignore the current directory and packages only root has
	my $missing = sub { return grep { system("/usr/bin/python3 -I -c 'import $_' >/dev/null 2>&1") != 0 } sort keys %pypackages; };
	my @modules = $missing->();
	if ( !@modules ) {
		LOGOK "All Python packages are installed - nothing to do.";
	} else {
		my $olderrors = $errors;
		apt_update();
		apt_install( map { $pypackages{$_} } @modules );
		$errors = $olderrors;
		if ( @modules = $missing->() ) {
			my $names = join( ' ', map { $pypackages{$_} } @modules );
			LOGWARN "Could not install $names - Python plugins may not reach the Miniserver or the MQTT broker. Please install it later: sudo apt-get install $names";
		} else {
			LOGOK "The missing Python packages are installed.";
		}
	}
}

# ---------------------------------------------------------------------------
# Restart MQTT Gateway V2
#
# rsync replaced sbin/mqtt_gateway.py, but the running gateway keeps the old
# code until it is restarted - since 4.0.1.7 that is the firewall guard
# (d14cc1cd) and the V1 send behaviour (#1620, #1622). bootstart is the same
# way as at boot: it starts only with Gatewayautostart, so a gateway stopped
# on purpose stays stopped. Gateway V1 is not touched.
# ---------------------------------------------------------------------------
my $cfg = LoxBerry::JSON->new()->open( filename => "$lbsconfigdir/general.json", readonly => 1 );
my $gwversion = ( $cfg && $cfg->{Mqtt} ) ? ( $cfg->{Mqtt}->{Gatewayversion} // 1 ) : 1;
my $autostart = ( $cfg && $cfg->{Mqtt} ) ? ( $cfg->{Mqtt}->{Gatewayautostart} // 1 ) : 1;

if ( $gwversion ne '2' ) {
	LOGINF "MQTT Gateway V1 is active - nothing to restart.";
} elsif ( !is_enabled($autostart) ) {
	LOGINF "MQTT Gateway V2 was stopped on purpose - it stays stopped.";
} else {
	LOGINF "Restarting MQTT Gateway V2, so it runs the updated code...";
	my ($gexitcode) = execute( command => "$lbhomedir/sbin/mqtt-handler.pl action=bootstart", log => $log );
	if ( $gexitcode == 0 ) {
		LOGOK "MQTT Gateway V2 restarted.";
	} else {
		LOGWARN "Restarting MQTT Gateway V2 failed (exit code $gexitcode) - the gateway watchdog or the next reboot starts it.";
	}
}

# ---------------------------------------------------------------------------
# Make the cron jobs mqttfinderwatchdog and 03-healthcheck executable
#
# Both files were stored in the repository without the executable bit. Boxes
# installed with 4.0.0.12 or later therefore never ran the MQTT Finder watchdog,
# and the healthcheck after a reboot is missing on fresh installations as well.
# system/ is excluded from rsync, so the bit has to be set here. This must run
# before the finder is stopped below: the watchdog starts it again.
# ---------------------------------------------------------------------------
LOGINF "Making the MQTT Finder watchdog and the healthcheck after reboot executable...";
foreach my $cronjob ( 'cron.01min/mqttfinderwatchdog', 'cron.reboot/03-healthcheck' ) {
	my $file = "$lbhomedir/system/cron/$cronjob";
	next if ( !-e $file );
	execute( command => "chmod +x $file", log => $log );
}

# ---------------------------------------------------------------------------
# Restart MQTT Finder
#
# rsync replaced sbin/mqttfinder.pl, but the running finder keeps the old code
# until it is restarted (#1575, #1685). It is only stopped here: the finder
# watchdog (cron.01min) starts it again as user loxberry. If the finder is
# disabled, there is nothing to stop.
# ---------------------------------------------------------------------------
LOGINF "Stopping the MQTT Finder, the finder watchdog starts it with the updated code...";
execute( command => "pkill -f '$lbhomedir/sbin/[m]qttfinder.pl'", log => $log, ignoreerrors => 1 );

# ---------------------------------------------------------------------------
# Login page for the web interface instead of the browser's Basic auth popup
#
# system/apache2/conf-available/loxberry-formlogin.conf switches requests
# without an Authorization header to mod_auth_form (/system/login.cgi).
# Requests that send credentials themselves (Miniserver, scripts, plugins)
# keep using Basic auth. system/ is excluded from rsync, so the file is copied
# explicitly. If the modules cannot be enabled, configtest fails or Apache does
# not come back, the conf and the modules enabled here are disabled again -
# webfrontend/htmlauth/.htaccess then keeps Basic auth.
# ---------------------------------------------------------------------------
LOGINF "Enabling the login page of the web interface...";
copy_to_loxberry('/system/apache2/conf-available/loxberry-formlogin.conf');

# The key of the session cookie lives in /etc/loxberry (root only), created by
# sbin/apache-session-secret.sh on Apache's start. A key file in config/system
# can only come from a test install of an earlier version of this change - it
# is readable for the user loxberry there, so it is not used any more.
unlink "$lbhomedir/config/system/apache-session.key" if ( -e "$lbhomedir/config/system/apache-session.key" );

{
	# Remember which modules this update enables itself, so that a failure
	# leaves Apache exactly as it was (also if one of the modules is the cause).
	my @flmods    = qw(request session session_cookie session_crypto auth_form headers);
	my @flnewmods = grep { !-e "$lbhomedir/system/apache2/mods-enabled/$_.load" } @flmods;
	LOGINF "Apache modules enabled by this update: " . ( @flnewmods ? "@flnewmods" : "none (all were enabled already)" );

	# Disables the login page and the modules enabled above. Returns 1 if the
	# Apache configuration is valid afterwards.
	my $flrollback = sub {
		execute( command => "a2disconf -q loxberry-formlogin 2>&1", log => $log, ignoreerrors => 1 );
		if (@flnewmods) {
			execute( command => "a2dismod -q -f @flnewmods 2>&1", log => $log, ignoreerrors => 1 );
		}
		my ($retestexit) = execute( command => "apache2ctl configtest 2>&1", log => $log );
		if ( $retestexit == 0 ) {
			LOGINF "Final state: login page disabled, modules as before the update (" . ( @flnewmods ? "disabled again: @flnewmods" : "none changed" ) . "), Apache configtest OK - the web interface keeps the Basic auth popup.";
			return 1;
		}
		LOGERR "Final state: login page and its modules are disabled again, but Apache configtest still fails - please check the Apache configuration.";
		return 0;
	};

	my ($flmodexit)  = execute( command => "a2enmod -q @flmods 2>&1", log => $log );
	my ($flconfexit) = execute( command => "a2enconf -q loxberry-formlogin 2>&1", log => $log );
	my ($fltestexit) = execute( command => "apache2ctl configtest 2>&1", log => $log );

	if ( $flmodexit != 0 or $flconfexit != 0 or $fltestexit != 0 ) {
		LOGWARN "The login page could not be enabled (a2enmod: $flmodexit, a2enconf: $flconfexit, configtest: $fltestexit) - undoing the change.";
		$errors++ if !$flrollback->();
	} elsif ( system("systemctl is-active --quiet apache2.service") != 0 ) {
		LOGINF "Final state: login page and modules enabled, configtest OK. Apache is not running - the login page is active with its next start.";
	} else {
		# No restart: an update started from the WebUI runs in the cgroup of
		# apache2.service, a restart would end the update itself. A graceful
		# reload loads the new modules as well.
		execute( command => "systemctl reload apache2.service", log => $log, ignoreerrors => 1 );
		sleep(2);
		if ( system("systemctl is-active --quiet apache2.service") == 0 ) {
			LOGOK "Final state: Apache reloaded - the login page is active.";
			LOGINF "Note: a browser link or bookmark with credentials in the address (http://user:password\@loxberry/admin/...) now opens the login page. Use /auth/ instead of /admin/ in such links - /auth/ keeps Basic auth. Scripts, curl and the Miniserver are not affected.";
		} else {
			LOGERR "Apache is not running after enabling the login page - undoing the change...";
			$flrollback->();
			execute( command => "systemctl reload-or-restart apache2.service", log => $log, ignoreerrors => 1 );
			sleep(2);
			if ( system("systemctl is-active --quiet apache2.service") == 0 ) {
				LOGINF "Apache is running again with the Basic auth popup.";
			} else {
				LOGERR "Apache is still not running.";
			}
			$errors++;
		}
	}
}

LOGOK "Update script $0 finished." if ($errors == 0);
LOGERR "Update script $0 finished with errors." if ($errors != 0);

# End of script
exit($errors);


# Returns the number of errors (0 or 1)
sub fix_apache_status_confs
{
	my @files = @_;

	my %old;
	my %new;
	foreach my $file (@files) {
		my $content = read_conf($file);
		if ( !defined $content ) {
			LOGINF "$file not found - skipped.";
			next;
		}
		my $changed = $content;
		next if ( !( $changed =~ s/^([ \t]*)Require[ \t]+local[ \t]*(?=\r?$)/$1Require ip 127.0.0.0\/8 ::1/mgi ) );
		$old{$file} = $content;
		$new{$file} = $changed;
	}
	if ( !%new ) {
		LOGOK "The Apache status pages are not affected - nothing to do.";
		return 0;
	}

	my $active = apache_active();
	my %before = $active ? apache_ports() : ();

	my $restore = sub {
		write_conf( $_, $old{$_} ) foreach ( sort keys %old );
	};

	foreach my $file ( sort keys %new ) {
		if ( !write_conf( $file, $new{$file} ) ) {
			LOGERR "Could not write $file: $!";
			$restore->();
			return 1;
		}
		LOGINF "$file: \"Require local\" replaced by \"Require ip 127.0.0.0/8 ::1\".";
	}

	my ($cexitcode) = execute( command => "apache2ctl configtest 2>&1", log => $log );
	if ( $cexitcode != 0 ) {
		LOGERR "Apache configtest failed - restoring the status page configuration.";
		$restore->();
		return 1;
	}
	if ( !$active ) {
		LOGOK "Apache is not running - the change applies with its next start.";
		return 0;
	}

	# A graceful reload does not cut off the request of an update started from the WebUI
	execute( command => "systemctl reload apache2.service", log => $log, ignoreerrors => 1 );
	my @worse;
	for ( 1 .. 10 ) {
		sleep(1);
		my %after = apache_ports();
		@worse = grep { !$after{$_} } sort keys %before;
		push @worse, 'service' if ( !apache_active() );
		last if ( !@worse );
	}
	if (@worse) {
		LOGERR "Apache does not answer any more after the reload (@worse) - restoring the status page configuration.";
		$restore->();
		execute( command => "systemctl reload-or-restart apache2.service", log => $log, ignoreerrors => 1 );
		return 1;
	}
	LOGOK "Apache reloaded - the status pages are only readable from the LoxBerry itself now.";
	return 0;
}

sub apache_active
{
	return system("systemctl is-active --quiet apache2.service") == 0 ? 1 : 0;
}

# Ports from ports.conf that answer on the loopback address: ( "http:80" => 1, ... )
sub apache_ports
{
	my %ok;
	my $conf = read_conf("$lbhomedir/system/apache2/ports.conf") // '';
	my %ports = map { $_ => 1 } $conf =~ /^[ \t]*Listen[ \t]+(?:\S+:)?(\d+)/mgi;
	foreach my $port ( sort keys %ports ) {
		foreach my $scheme ( 'http', 'https' ) {
			my $code = qx { curl -s -k -o /dev/null -m 10 -w '%{http_code}' '$scheme://127.0.0.1:$port/' 2>/dev/null };
			# The wrong scheme for a port gives 000 or 400 and is not counted
			$ok{"$scheme:$port"} = 1 if ( $code =~ /^(2\d\d|3\d\d|401)$/ );
		}
	}
	return %ok;
}

sub read_conf
{
	my ($file) = @_;
	open( my $fh, '<', $file ) or return undef;
	local $/;
	my $content = <$fh>;
	close($fh);
	return $content;
}

sub write_conf
{
	my ( $file, $content ) = @_;
	open( my $fh, '>', $file ) or return 0;
	print $fh $content;
	return close($fh) ? 1 : 0;
}
