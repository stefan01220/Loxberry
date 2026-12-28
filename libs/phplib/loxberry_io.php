<?php

require_once "loxberry_system.php";

$mem_sendall_sec = 3600;
$mem_sendall = 0;
$udp_delimiter = '=';

$LBIOVERSION = "3.0.1.1";

// msudp_send
function msudp_send($msnr, $udpport, $prefix, $params)
{
	global $udpsocket;
	global $udp_delimiter;
	$delimiter = $udp_delimiter ?? '=';
	
	if(empty($udpport) || $udpport > 65535) {
		error_log("UDP port $udpport invalid or not defined\n");
		return 0;
	}
	
	$ms = LBSystem::get_miniservers();
	if (!isset($ms[$msnr])) {
		error_log("Miniserver $msnr not defined\n");
		return 0;
	}
	if (!empty($prefix)) {
		$prefix = "$prefix: ";
	} else {
		$prefix = "";
	}
	
	// Handle socket
	if (!isset($udpsocket)) {
		// check if this is IPv4 or IPv6 address, or unknown
		$is_v6 = is_enabled( $ms[$msnr]['IPv6Format'] );
		if( !$is_v6 ) {
			$is_v4 = filter_var( $ms[$msnr]['IPAddress'] );
		}
		// error_log("Is V6: $is_v6 Is V4: $is_v4");
		
		// Try IPv4
		if( !$is_v6 ) {
			$udpsocket = socket_create(AF_INET, SOCK_DGRAM, SOL_UDP);
			if( $udpsocket === FALSE ) {
				$ipv4_failed = socket_last_error($udpsocket);
				socket_clear_error($udpsocket); 
				if (!$is_v4) {
					$is_v6 = true;
				}
			}
		}
		if( $is_v6 ) {
			$udpsocket = socket_create(AF_INET6, SOCK_DGRAM, SOL_UDP);
			if( $udpsocket === FALSE ) {
				$ipv6_failed = socket_last_error($udpsocket);
				socket_clear_error($udpsocket); 
			}
		}
		
		if($udpsocket == NULL) {
			$error = "Could not create udp socket: ";
			if($ipv4_failed) {
				$error .= "IPv4: $ipv4_failed ";
			}
			if($ipv6_failed) {
				$error .= "IPv6: $ipv6_failed ";
			}
			error_log($error);
			return 0;
		}
	}
	
	// Handle sending a raw string
	if(!is_array($params)) {
		$message = substr($prefix.$params, 0, 250);
		$udpresp = _udp_send($udpsocket, $message, $ms[$msnr]['IPAddress'], $udpport);
		if(!empty($udpresp)) {
			return 0;
		} else {
			return "OK";
		}
	}
	// Handle sending multiple values
	$parinline = 0;
	$udperror = 0;
	$line = "";
	foreach ($params as $param => $value) {
		// echo "Param: $param Value $value\n";
		$parinline++;
		$oldline = $line;
		$line .= $param . $delimiter . $value . ' ';
		// echo "Line: $line\n";
		$currlen = strlen($prefix) + strlen($line);
		if ($parinline == 1 && $currlen > 220) {
			// If this is the first parameter and it is to long - skip
			error_log("msudp_send: Line with one parameter is too long. Parameter $param Value $value skipped.");
			$line = $oldline;
			$udperror = 1;
			continue;
		}
		if ($currlen > 220) {
			// If we've reached the max length, send the old line
			$message = $prefix.$oldline;
			$udpresp = _udp_send($udpsocket, $message, $ms[$msnr]['IPAddress'], $udpport);
			if(!empty($udpresp)) {
				$udperror = 1;
			}
			$line = $param . $delimiter . $value . ' ';
			$parinline = 1;
		}
	}

	// Send the rest if $line has items
	if (!empty($line)) {
		$message = $prefix.$line;
		$udpresp = _udp_send($udpsocket, $message, $ms[$msnr]['IPAddress'], $udpport);
		if(!empty($udpresp)) {
			$udperror = 1;
		}
	}
	
	// Return
	if($udperror != 0) {
		return Null;
	} else {
		return "OK";
	}
}

// _udp_send (internal)
function _udp_send($udpsocket, $message, $ip, $udpport)
{
	// echo "Send message: $message\n";
	$udperror = Null;
	$udpsent = socket_sendto($udpsocket, $message, strlen($message), 0, $ip, $udpport);	
	if ($udpsent == NULL) {
		$udperror = "socket_sentto returned an error. ";
	}
	return $udperror;
}
// msudp_send_mem
function msudp_send_mem($msnr, $udpport, $prefix, $params)
{
	global $mem_sendall_sec;
	global $mem_sendall;
	
	$memfile = "/run/shm/msudp_mem_{$msnr}_{$udpport}.json";
	$mem_changed = false;
	
	if(empty($udpport) || $udpport > 65535) {
		error_log("UDP port $udpport invalid or not defined\n");
		return 0;
	}
	
	if(file_exists($memfile)) {
		// echo "Read file\n";
		$jsonstr = file_get_contents($memfile);
		if(isset($jsonstr)) {
			$mem = json_decode($jsonstr, true);
		}
	}
	
	// Section is defined by the prefix
	if(empty($prefix)) {
		$prefixsection = "Params";
	} else {
		$prefixsection = $prefix;
	}
	// echo "Prefixsection: $prefixsection\n";
	
	if(empty($mem['Main']['timestamp'])) {
		// echo "Set new timestamp\n";
		$mem['Main']['timestamp'] = time();
	}
	if( $mem['Main']['timestamp'] < (time()-$mem_sendall_sec) ) {
		// echo "timestamp requires resending\n";
		$mem_sendall = 1;
	}
	
	if ( empty($mem['Main']['lastMSRebootCheck']) || $mem['Main']['lastMSRebootCheck'] < (time()-300)) {
		// Check if Miniserver was rebooted after 5 minutes
		$mem['Main']['lastMSRebootCheck'] = time();
		list($newtxp, $code) = mshttp_call($msnr, "/dev/lan/txp");
		// echo "newtxp: $newtxp Code: $code\n";
		if($code == "200") {
			if( !isset($mem['Main']['MSTXP']) || $newtxp < $mem['Main']['MSTXP'] ) {
				$mem_sendall = 1;
			}
			// Always keep the latest value, otherwise the next reboot is not recognized
			$mem['Main']['MSTXP'] = $newtxp;
		}
		$mem_changed = true;
	}
	//echo "mem_sendall: $mem_sendall\n";
	
	if( $mem_sendall <> 0 ) {
		$mem_main_tmp = $mem['Main'];
		$mem = Null;
		$mem['Main'] = $mem_main_tmp;
		$mem['Main']['timestamp'] = time();
		$mem_sendall = 0;
	}
	
	$newparams = array();
	
	foreach ($params as $param => $value) {
		if( !isset($mem[$prefixsection][$param]) || $mem[$prefixsection][$param] !== $value ) {
			// Param has changed
			// echo "Param changed: $param = $value\n";
			$newparams[$param] = $value;
		}
	}
	
	if(!empty($newparams)) {
		$udpres = msudp_send($msnr, $udpport, $prefix, $newparams);
		if ($udpres != null) {
			if(!isset($mem[$prefixsection])) {
				$mem[$prefixsection] = array();
			}
			// array_replace keeps numeric names, array_merge would renumber them
			$mem[$prefixsection] = array_replace($mem[$prefixsection], $newparams);
			$mem_changed = true;
		}
	} else {
		$udpres = "cached";
	}
	
	if($mem_changed) {
		_mem_write($memfile, $mem);
	}
	
	return $udpres;
}

// _mem_write (internal)
// Saves the memory of msudp_send_mem and mshttp_send_mem
function _mem_write($memfile, $mem)
{
	file_put_contents($memfile, json_encode( $mem, JSON_PRETTY_PRINT, 20));
	chown($memfile, "loxberry");
	chgrp($memfile, "loxberry");
}

// mshttp_call
// Returns: array( $value, $code, $resp )
function mshttp_call($msnr, $command) 
{
	return array_slice(_mshttp_call($msnr, $command), 0, 3);
}

// _mshttp_call (internal)
// Like mshttp_call, with a fourth element: true if the request did not reach the
// Miniserver (no connection, or HTTP 5xx).
// $connecttimeout is the longest time in seconds to wait for the connection
function _mshttp_call($msnr, $command, $connecttimeout = null)
{
	$ms = LBSystem::get_miniservers();
	if (!isset($ms[$msnr])) {
		error_log("Miniserver $msnr not defined\n");
		return array (null, 601, null, true);
	}
	
	$FullURI = $ms[$msnr]['FullURI'];
	
	$url = $FullURI . $command;
	
	$ch = curl_init($url); 
	curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
	curl_setopt($ch, CURLOPT_HEADER, false);
	curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, false);
	curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, false);
	if($connecttimeout) {
		curl_setopt($ch, CURLOPT_CONNECTTIMEOUT, $connecttimeout);
	}
	$resp = curl_exec($ch);
	$curl_code = curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
	// Still 0 if there was no connection, so nothing was sent
	$pretransfer = curl_getinfo($ch, CURLINFO_PRETRANSFER_TIME);
	unset($ch);
	
	if($curl_code != 200) {	
   // echo "Errors occured\n";
		error_log("mshttp_call: Error fetching $url: HTTP $curl_code");
		return array (null, 500, null, $curl_code >= 500 || ($curl_code == 0 && $pretransfer == 0));
	}
	
	preg_match ( '/value\=\"(.*?)\"/' , $resp, $matches );
	$value = $matches[1];
	preg_match ( '/Code\=\"(.*?)\"/' , $resp, $matches );
	$code = $matches[1];

	return array ($value, $code, $resp, false);

}

// mshttp_call2
// Enhanced variant of mshttp_call. Returns the full response body plus a
// detailed responseinfo array and supports additional options.
//
// Options (assoc array):
//   'timeout'             Request timeout in seconds (default 5)
//   'ssl_verify_mode'     Verify the SSL peer certificate (default 0 = off)
//   'ssl_verify_hostname' Verify the SSL hostname (default 0 = off)
//   'filename'            If set, the response body is written to this file
//
// Returns: array( $body, $responseinfo )
//   $body         The response body, or null on failure
//   $responseinfo Assoc array with the keys:
//                   code     -> HTTP response code (601 = Miniserver unknown)
//                   status   -> HTTP status line
//                   error    -> 0 = ok, 1 = error
//                   message  -> human-readable status message
//                   filename -> set if the body was written to a file
function mshttp_call2($msnr, $command, $options = array())
{
	$responseinfo = array();

	$timeout             = isset($options['timeout']) ? $options['timeout'] : 5;
	$ssl_verify_mode     = isset($options['ssl_verify_mode']) ? $options['ssl_verify_mode'] : 0;
	$ssl_verify_hostname = isset($options['ssl_verify_hostname']) ? $options['ssl_verify_hostname'] : 0;
	$filename            = isset($options['filename']) ? $options['filename'] : null;

	$ms = LBSystem::get_miniservers();
	if (!isset($ms[$msnr])) {
		error_log("Miniserver $msnr not found or configuration not finished");
		$responseinfo['code'] = 601;
		$responseinfo['error'] = 1;
		$responseinfo['message'] = "Miniserver $msnr not found or configuration not finished";
		return array(null, $responseinfo);
	}

	$FullURI = $ms[$msnr]['FullURI'];
	$url = $FullURI . $command;

	$ch = curl_init($url);
	curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
	curl_setopt($ch, CURLOPT_HEADER, false);
	curl_setopt($ch, CURLOPT_TIMEOUT, $timeout);
	curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, $ssl_verify_mode ? true : false);
	curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, $ssl_verify_hostname ? 2 : 0);
	$resp = curl_exec($ch);
	$curl_code = curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
	$curl_error = curl_error($ch);
	unset($ch);

	$responseinfo['code'] = $curl_code;
	$responseinfo['status'] = $curl_code . ($curl_error ? " " . $curl_error : "");

	// Request failed completely (transport error or HTTP error status)
	if ($resp === false || $curl_code < 200 || $curl_code >= 400) {
		$responseinfo['error'] = 1;
		$responseinfo['message'] = "$command FAILED - Error " . $curl_code . ": " . $responseinfo['status'];
		error_log("mshttp_call2: " . $responseinfo['message']);
		return array(null, $responseinfo);
	}

	$responseinfo['error'] = 0;
	$responseinfo['message'] = "Request ok";

	if ($filename !== null) {
		if (@file_put_contents($filename, $resp) === false) {
			$err = error_get_last();
			$responseinfo['error'] = 1;
			$responseinfo['message'] = "Could not write file $filename: " . ($err ? $err['message'] : '');
		} else {
			$responseinfo['filename'] = $filename;
		}
	}

	return array($resp, $responseinfo);
}

// mshttp_get
function mshttp_get($msnr, $inputs)
{
	$ms = LBSystem::get_miniservers();
	if (!isset($ms[$msnr])) {
		error_log("Miniserver $msnr not defined or configuration not finished\n");
		return;
	}
	
	if(!is_array($inputs)) {
		$inputs = array ( $inputs );
		$input_was_string = true;
	}
	
	foreach ($inputs as $input) {
		// echo "Querying param: $input\n";
		list($respvalue, $respcode, $rawdata) = mshttp_call($msnr, "/dev/sps/io/" . rawurlencode($input) . '/all'); 
		// echo "Responseval: $respvalue Respcode: $respcode\n";
		if($respcode == 200) {
			// Workaround for analogue outputs always return 0
			$respvalue_filtered = filter_var( $respvalue, FILTER_SANITIZE_NUMBER_FLOAT, FILTER_FLAG_ALLOW_FRACTION );
			// echo "respvalue_filtered: $respvalue_filtered\n";
			if( $respvalue_filtered != "" && $respvalue_filtered == 0) {
				if( strpos( $rawdata, '<output name="' ) == FALSE ) {
					# Not found - we require to request the value without /all
					list($respvalue, $respcode, $rawdata) = mshttp_call($msnr, "/dev/sps/io/" . rawurlencode($input) ); 
				}
			}
			$response[$input] = $respvalue;
		} else {
			$response[$input] = null;
		}
	}
	
	if (isset($input_was_string)) {
		
		return array_values($response)[0];
	} else {
		return $response;
	}
}

// mshttp_send
function mshttp_send($msnr, $inputs, $value = null)
{
	
	$ms = LBSystem::get_miniservers();
	if (!isset($ms[$msnr])) {
		error_log("Miniserver $msnr not defined or configuration not finished\n");
		return;
	}
	
	if(!is_array($inputs)) {
		if($value === null) {
			error_log("mshttp_send: Input string provided, but value missing");
			return;
		}
		// echo "Input is flat\n";
		$inputs = [ $inputs => $value ];
		$input_was_string = true;
	}
	
	list($response) = _mshttp_send($msnr, $inputs);
	
	if (isset($input_was_string)) {
		
		return array_values($response)[0];
	} else {
		return $response;
	}
}

// _mshttp_send (internal)
// Returns: array( $response, $notreached )
//   $response   Response value of every input, null if it failed
//   $notreached Names that did not reach the Miniserver, see _mshttp_call
function _mshttp_send($msnr, $inputs, $connecttimeout = null)
{
	$response = null;
	$notreached = array();
	
	foreach ($inputs as $input => $val) {
		// echo "Sending param: $input = $val \n";
		$result = _mshttp_call($msnr, '/dev/sps/io/' . rawurlencode($input) . '/' . rawurlencode($val), $connecttimeout); 
		if($result[1] == 200) {
			$response[$input] = $result[0];
		} else {
			$response[$input] = null;
			if( $result[3] ) {
				$notreached[] = $input;
			}
		}
	}
	
	return array($response, $notreached);
}

// mshttp_send_mem
function mshttp_send_mem($msnr, $params, $value = null)
{
	global $mem_sendall_sec;
	global $mem_sendall;
	
	$memfile = "/run/shm/mshttp_mem_{$msnr}.json";
	$mem_changed = false;
	
	if(file_exists($memfile)) {
		// echo "Read file\n";
		$jsonstr = file_get_contents($memfile);
		if(isset($jsonstr)) {
			$mem = json_decode($jsonstr, true);
		}
	}
	
	if(empty($mem['Main']['timestamp'])) {
		$mem['Main']['timestamp'] = time();
	}
	
	if( $mem['Main']['timestamp'] < (time()-$mem_sendall_sec) ) {
		$mem_sendall = 1;
	}
	
	if ( empty($mem['Main']['lastMSRebootCheck']) || $mem['Main']['lastMSRebootCheck'] < (time()-300)) {
		// Check if Miniserver was rebooted after 5 minutes
		$mem['Main']['lastMSRebootCheck'] = time();
		list($newtxp, $code) = _mshttp_call($msnr, "/dev/lan/txp", 1);
		// echo "newtxp: $newtxp Code: $code\n";
		if($code == "200") {
			if( !isset($mem['Main']['MSTXP']) || $newtxp < $mem['Main']['MSTXP'] ) {
				$mem_sendall = 1;
			}
			// Always keep the latest value, otherwise the next reboot is not recognized
			$mem['Main']['MSTXP'] = $newtxp;
		}
		$mem_changed = true;
	}
	//echo "mem_sendall: $mem_sendall\n";
	
	if( $mem_sendall <> 0 ) {
		$mem['Params'] = Null;
		$mem['Main']['timestamp'] = time();
		$mem_sendall = 0;
	}
	
	if(!is_array($params)) {
		if($value === null) {
			error_log("mshttp_send_mem: Input string provided, but value missing");
			return;
		}
		// echo "Input is flat\n";
		$params = [ $params => $value ];
		$input_was_string = true;
	}
	
	
	$newparams = array();
	
	foreach ($params as $param => $value) {
		if( !isset($mem['Params'][$param]) || $mem['Params'][$param] !== $value ) {
			// Param has changed
			// echo "Param changed: $param = $value\n";
			$newparams[$param] = $value;
		}
	}
	
	if(!empty($newparams)) {
		list($httpres, $notreached) = _mshttp_send($msnr, $newparams, 1);
		if(!isset($mem['Params'])) {
			$mem['Params'] = array();
		}
		// array_replace keeps numeric names, array_merge would renumber them
		$mem['Params'] = array_replace($mem['Params'], $newparams);
		// Send these again with the next call, even if the value is unchanged
		foreach ($notreached as $param) {
			unset($mem['Params'][$param]);
		}
		$mem_changed = true;
	}
	
	if($mem_changed) {
		_mem_write($memfile, $mem);
	}
	
	// We need to generate a response for all values if it came from ram
	foreach ($params as $param => $value) {
		if(isset($mem['Params'][$param])) {
			$httpres[$param] = $value;
		}
	}
	
	if (isset($input_was_string)) {
		return array_values($httpres)[0];
	} else {
		return $httpres;
	}
}


// ##################################################################################
// # MQTT functions                                                                 #
// ##################################################################################

// Read MQTT connection details and credentials from MQTT plugin
function mqtt_connectiondetails() {

	$generaljson = LBSystem::generaljson();

	$cred = array();
	$cred['brokerhost']    = $generaljson->Mqtt->Brokerhost;
	$cred['brokerport']    = $generaljson->Mqtt->Brokerport;   // plain port — always set, backward compatible
	$cred['websocketport'] = !empty($generaljson->Mqtt->Websocketport) ? $generaljson->Mqtt->Websocketport : "9001";
	$cred['brokeruser']    = $generaljson->Mqtt->Brokeruser;
	$cred['brokerpass']    = $generaljson->Mqtt->Brokerpass;
	$cred['udpinport']     = $generaljson->Mqtt->Udpinport;
	$cred['brokeraddress'] = $cred['brokerhost'] . ":" . $cred['brokerport'];

	$use_local = is_enabled($generaljson->Mqtt->Uselocalbroker ?? 'true');

	if ($use_local && is_enabled($generaljson->Mqtt->Tlsenabled ?? 'false')) {
		$cred['tls']               = true;
		$cred['tls_verify']        = false;
		$cred['tls_cafile']        = '/etc/mosquitto/tls/ca.crt';
		$cred['tls_brokerport']    = $generaljson->Mqtt->Tlsport ?? 8883;
		$cred['tls_brokeraddress'] = $cred['brokerhost'] . ":" . $cred['tls_brokerport'];
	} elseif (!$use_local && is_enabled($generaljson->Mqtt->TlsExternalEnabled ?? 'false')) {
		$cred['tls']               = true;
		$cred['tls_verify']        = is_enabled($generaljson->Mqtt->TlsExternalValidatecert ?? 'false');
		$cred['tls_cafile']        = '/opt/loxberry/config/system/mqtt_external_ca.crt';
		$cred['tls_brokerport']    = $generaljson->Mqtt->Brokerport;   // external: TLS on the same port
		$cred['tls_brokeraddress'] = $cred['brokeraddress'];
	} else {
		$cred['tls'] = false;
	}

	return $cred;

}

function mqtt_connect()
{
	global $iomqtt_object;


	if( is_object($iomqtt_object) ) {
		return $iomqtt_object->mqtt;
	}
	
	$mqttcreds = mqtt_connectiondetails();
	if( !is_array($mqttcreds) ) 
	{
		error_log("MQTT Gateway not installed");
		return;
	} else {
		require_once "phpMQTT/phpMQTT.php";
		$iomqtt_object = new lbmqtt($mqttcreds);
		return $iomqtt_object->mqtt;
	}
}	

function lbmqtt_createobject()
{
	global $lbmqtt_object;
	$mqttcreds = mqtt_connectiondetails();
	if( !is_array($mqttcreds) ) 
	{
		error_log("MQTT Gateway not installed");
		return;
	} else {
		require_once "phpMQTT/phpMQTT.php";
		$lbmqtt_object = new lbmqtt($mqttcreds);
	}
	
}

// Options (optional): ['expiry' => 3600] - the broker deletes the message after this number of seconds
function mqtt_set($topic, $content, $retain=false, $options=null) 
{
	global $lbmqtt_object;
	
	if( !is_object($lbmqtt_object) ) {
		lbmqtt_createobject();
	}
	if( !is_object($lbmqtt_object) ) {
		error_log("mqtt_set-> Error establishing mqtt connection - MQTT Gateway installed?");
		return;
	}
	error_log("mqtt_set-> $topic -> $content (retain " . (!empty($retain) ? "true" : "false") . ")");
	if( $lbmqtt_object->set($topic, $content, $retain, $options) === false ) {
		return;
	}
	return $topic;
}

function mqtt_publish($topic, $value, $options=null) {
	return mqtt_set( $topic, $value, false, $options );
}

function mqtt_retain($topic, $value, $options=null) {
	return mqtt_set( $topic, $value, true, $options );
}

function mqtt_get(...$args) 
{
	global $lbmqtt_object;
	
	if( !is_object($lbmqtt_object) ) {
		lbmqtt_createobject();
	}
	if( !is_object($lbmqtt_object) ) {
		error_log("mqtt_set-> Error establishing mqtt connection - MQTT Gateway installed?");
		return;
	}
	
	return $lbmqtt_object->get(...$args);
}


//////////////////////
/* Class lbmqtt     */
//////////////////////
class lbmqtt
{
	private $topicvalues = array();
	private $connect_failed = 0;
	private $mqtt5 = null;		// second connection (MQTT 5), only for messages with an expiry time
	private $mqtt5_unsupported = false;
	
	public function __construct($mqttcreds)
	{
		$this->mqttcreds = $mqttcreds;
		$this->_client_id = uniqid(gethostname()."_LoxBerry");
		$this->_mqttconn = $this->_connect();
	}

	private function _connect()
	{
		$this->mqtt = $this->_client($this->_client_id);
		if ($this->mqtt->connect(true, NULL, $this->mqttcreds['brokeruser'], $this->mqttcreds['brokerpass'])) {
			error_log("MQTT ({$this->mqttcreds['brokerhost']}) accessible by \e[94m\$mqtt\e[0m");
		}
	}

	private function _client($client_id)
	{
		if (!empty($this->mqttcreds['tls'])) {
			$host = $this->mqttcreds['brokerhost'];
			$port = $this->mqttcreds['tls_brokerport'];
			$mqtt = new Bluerhinos\phpMQTT($host, $port, $client_id);
			if (empty($this->mqttcreds['tls_verify'])) {
				$mqtt->set_ssl_options(['verify_peer' => false, 'verify_peer_name' => false]);
			} elseif (!empty($this->mqttcreds['tls_cafile']) && file_exists($this->mqttcreds['tls_cafile'])) {
				$mqtt->set_ssl_options(['verify_peer' => true, 'verify_peer_name' => true, 'cafile' => $this->mqttcreds['tls_cafile']]);
			}
		} else {
			$mqtt = new Bluerhinos\phpMQTT($this->mqttcreds['brokerhost'], $this->mqttcreds['brokerport'], $client_id);
		}
		return $mqtt;
	}
	
	// Connects again after a pause (the broker closes idle connections) or a restart of the broker
	private function _ready($mqtt)
	{
		if ($mqtt->connected()) {
			return true;
		}
		if (time() - $this->connect_failed < 10) {
			return false;	// do not wait for the broker with every value
		}
		if (@$mqtt->connect(true, NULL, $this->mqttcreds['brokeruser'], $this->mqttcreds['brokerpass'])) {
			return true;
		}
		error_log("MQTT ({$this->mqttcreds['brokerhost']}) not reachable, values are not sent");
		$this->connect_failed = time();
		return false;
	}

	// Opens the MQTT 5 connection. Returns false if the broker does not support it.
	private function _connect5()
	{
		if ($this->mqtt5 or $this->mqtt5_unsupported or time() - $this->connect_failed < 10) {
			return (bool) $this->mqtt5;
		}
		$client = $this->_client($this->_client_id . "_5");
		$client->mqtt5 = true;
		if (@$client->connect(true, NULL, $this->mqttcreds['brokeruser'], $this->mqttcreds['brokerpass'])) {
			$this->mqtt5 = $client;
			return true;
		}
		if ($client->connack === 0x01 or $client->connack === 0x84) {
			error_log("mqtt_set-> The MQTT broker does not support MQTT 5. Values are sent without an expiry time.");
			$this->mqtt5_unsupported = true;
		}
		return false;
	}
	
	private function _send($topic, $content, $retain=false, $options=null) 
	{
		$expiry = is_array($options) ? ($options['expiry'] ?? null) : null;
		if ($expiry and (!preg_match('/^[1-9][0-9]{0,9}\z/', (string) $expiry) or $expiry > 4294967295)) {
			error_log("mqtt_set-> Expiry time '$expiry' is not a number of seconds and is ignored");
			$expiry = null;
		}
		// Once it is open, everything goes through the MQTT 5 connection to keep the order
		$mqtt = ($this->mqtt5 or ($expiry and $this->_connect5())) ? $this->mqtt5 : $this->mqtt;
		if (!$this->_ready($mqtt)) {
			return false;
		}
		$mqtt->publish( $topic, $content, 0, $retain, (int) $expiry);
		return true;
	}
	public function set($topic, $content, $retain=false, $options=null) 
	{
		return $this->_send($topic, $content, $retain, $options);
	}
	public function publish($topic, $content, $options=null) 
	{
		return $this->_send($topic, $content, false, $options);
	}
	public function retain($topic, $content, $options=null) 
	{
		return $this->_send($topic, $content, true, $options);
	}
	
	public function get($topic, $timeout_msecs = 250) {
		// $topics[$topic] = array("qos" => 0, "function" => '_procmsg');
		if (!$this->_ready($this->mqtt)) {
			return null;
		}
		$topics[$topic] = array("qos" => 0, "function" => array( $this, '_procmsg') );
		$this->mqtt->subscribe( $topics, 0 );
		
		$time = microtime(1);
		unset($this->topicvalues[$topic]);
		while($this->mqtt->proc(0) and microtime(1) < ($time+$timeout_msecs/1000) ) {
			if( isset($this->topicvalues[$topic]) ) {
				break;
			}
		}
		if( isset($this->topicvalues[$topic]) ) {
			return $this->topicvalues[$topic];
		} else {
			return null;
		}
	}
	
	public function _procmsg( $topic, $msg)
	{
	// error_log("Reveived $topic: $msg");	
	$this->topicvalues[$topic] = $msg;
	return $msg;
	}
	
}


?>