<?php
// test_global_cfg.php - offline test: a plugin may use the name $cfg for its
// own configuration without breaking the LoxBerry PHP libraries.
// Every case runs in its own PHP process, as the libraries cache general.json.
// Run with an own LBHOMEDIR so the productive installation is untouched:
//   LBHOMEDIR=/tmp/cfghome php test_global_cfg.php

$home = getenv("LBHOMEDIR");
if (!$home || strpos($home, "/tmp/") !== 0) {
	fwrite(STDERR, "Refusing to run without a throwaway LBHOMEDIR below /tmp\n");
	exit(2);
}
set_include_path(dirname(__DIR__) . PATH_SEPARATOR . get_include_path());

function write_generaljson($brokerhost)
{
	global $home;
	file_put_contents("$home/config/system/general.json", json_encode(array(
		"Base" => array("Clouddnsuri" => "dns.loxonecloud.com", "Lang" => "en",
			"Systemloglevel" => "4", "Theme" => "glass", "Version" => "4.0.1.8"),
		"Miniserver" => array("1" => array("Name" => "MS", "Ipaddress" => "192.0.2.10",
			"Admin" => "admin", "Pass" => "secret", "Port" => "80", "Porthttps" => "443",
			"Preferhttps" => "0", "Useclouddns" => "0", "Cloudurl" => "", "Cloudurlftpport" => "", "Note" => "")),
		"Mqtt" => array("Brokerhost" => $brokerhost, "Brokerport" => "1883", "Udpinport" => "11884",
			"Brokeruser" => "loxberry", "Brokerpass" => "mqttpass", "Uselocalbroker" => "1"),
		"Timeserver" => array("Timezone" => "Europe/Vienna"),
		"Webserver" => array("Port" => "80"),
	)));
}

$cases = array("set_after_read", "set_before_read", "lbjson_object", "not_used_by_plugin", "read_again");

if (!isset($argv[1])) {
	@mkdir("$home/config/system", 0755, true);
	@mkdir("$home/templates", 0755, true);
	if (!file_exists("$home/templates/system")) {
		symlink(dirname(__DIR__, 3) . "/templates/system", "$home/templates/system");
	}
	$failed = 0;
	foreach ($cases as $case) {
		write_generaljson("broker1");
		passthru(escapeshellarg(PHP_BINARY) . " " . escapeshellarg(__FILE__) . " $case", $rc);
		if ($rc !== 0) { $failed++; }
	}
	echo $failed ? "FAILED: $failed of " . count($cases) . " cases\n" : "All " . count($cases) . " cases passed\n";
	exit($failed ? 1 : 0);
}

// ---- One case, in the global scope like a plugin script ----

$case = $argv[1];
$errors = 0;
function t_is($got, $exp, $name)
{
	global $case, $errors;
	if ($got === $exp) { echo "ok - $case: $name\n"; return; }
	$errors++;
	echo "not ok - $case: $name (got " . json_encode($got) . ", expected " . json_encode($exp) . ")\n";
}
function check_libs($brokerhost)
{
	$cred = @mqtt_connectiondetails();
	t_is($cred["brokeraddress"], "$brokerhost:1883", "MQTT broker address");
	t_is($cred["brokeruser"], "loxberry", "MQTT user");
	t_is(LBSystem::systemloglevel(), "4", "system loglevel");
	t_is(strpos(LBWeb::get_head("Test"), "theme-glass.css") !== false, true, "theme of the user");
}
function global_brokerhost()
{
	global $cfg;
	return isset($cfg->Mqtt->Brokerhost) ? $cfg->Mqtt->Brokerhost : null;
}

require_once "loxberry_system.php";
require_once "loxberry_io.php";
require_once "loxberry_web.php";
require_once "loxberry_json.php";

switch ($case) {
	case "set_after_read":
		lbfriendlyname();
		$cfg = array("topic" => "myplugin");
		check_libs("broker1");
		t_is($cfg, array("topic" => "myplugin"), "configuration of the plugin unchanged");
		break;
	case "set_before_read":
		$cfg = array("topic" => "myplugin");
		$ms = LBSystem::get_miniservers();
		t_is($ms[1]["IPAddress"], "192.0.2.10", "Miniserver read");
		t_is($cfg, array("topic" => "myplugin"), "configuration of the plugin unchanged");
		check_libs("broker1");
		break;
	case "lbjson_object":
		file_put_contents("$home/plugin.json", '{ "Topic": "myplugin" }');
		$cfg = new LBJSON("$home/plugin.json");
		check_libs("broker1");
		t_is(@$cfg->Topic, "myplugin", "configuration of the plugin unchanged");
		break;
	case "not_used_by_plugin":
		LBSystem::read_generaljson();
		t_is(global_brokerhost(), "broker1", "global \$cfg still contains general.json");
		check_libs("broker1");
		break;
	case "read_again":
		LBSystem::read_generaljson();
		write_generaljson("broker2");
		$cfgwasread = null;
		LBSystem::read_generaljson();
		t_is(global_brokerhost(), "broker2", "global \$cfg updated");
		check_libs("broker2");
		break;
	default:
		t_is($case, "", "known case");
}
exit($errors ? 1 : 0);
