#!/usr/bin/perl

# Input parameters from loxberryupdate.pl:
# 	release: the final version update is going to (not the version of the script)
#   logfilename: The filename of LoxBerry::Log where the script can append
#   updatedir: The directory where the update resides
#   cron: If 1, the update was triggered automatically by cron

use LoxBerry::Update;
use LoxBerry::System;

init();

# apache2ctl lives in sbin - not every caller has it in PATH
$ENV{PATH} = '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin';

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
