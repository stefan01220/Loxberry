#!/usr/bin/php
<?php
	if( $argv[1] == 'skills' ) {
		echo "description=Do very flexible http and https requests\n";
		echo "link=https://wiki.loxberry.de/konfiguration/widget_help/widget_mqtt/mqtt_gateway_udp_transformers/udp_transformer_http2mqtt\n";
		echo "input=json\n";
		echo "output=json\n";
		exit();
	}
	
	// Remove the script name from parameters
	array_shift($argv);
	// Join together all command line arguments
	$commandline = implode( ' ', $argv );	
	// Parse json into an array
	$dataset = json_decode( $commandline, 1 );
	// Get the first element of the array
	$topic = array_key_first($dataset);
	$data = $dataset[$topic];
	
	$curlOptArr = array();
	$curlHeaderArr = array();
	
	// Syntax: URL [option:value ...] [POST/PUT data]
	list( $url, $postData ) = array_pad( explode( ' ', $data, 2 ), 2, '' );
	
	$querytype = "GET";
	$start = 0;
	$length = 2500;
	$timeout = 5;
	
	// Read the options after the URL. Everything behind the last option is the data to send.
	while( preg_match( '/^\s*(content-type|start|length|method|timeout):(\S*)(\s+|$)/i', $postData, $option ) ) {
		$postData = substr( $postData, strlen( $option[0] ) );
		$transVal = $option[2];
		if( $transVal === '' ) {
			continue;
		}
		
		switch ( strtolower( $option[1] ) ) {
			case "content-type": 
				$curlHeaderArr[] = "Content-Type: $transVal"; 
				break;
			case "start":
				$start = (int)$transVal;
				break;
			case "length":
				$length = (int)$transVal;
				break;
			case "method": // Query method GET, POST, PUT
				$querytype = $transVal;
				break;
			case "timeout":
				$timeout = (int)$transVal > 0 ? (int)$transVal : $timeout;
				break;
		}
	}
	$postData = trim( $postData );

	$curlOptArr[CURLOPT_URL] = $url;
	$curlOptArr[CURLOPT_TIMEOUT] = $timeout;
	$curlOptArr[CURLOPT_RETURNTRANSFER] = 1;
	$curlOptArr[CURLOPT_HTTPAUTH] = CURLAUTH_ANY;
	$curlOptArr[CURLOPT_HTTPHEADER] = $curlHeaderArr;
	$curlOptArr[CURLOPT_SSL_VERIFYPEER] = false;
	$curlOptArr[CURLOPT_SSL_VERIFYHOST] = false;

	$curlOptArr[CURLOPT_COOKIEJAR] = "/dev/shm/http2mqtt_curl_cookies.tmp";
	$curlOptArr[CURLOPT_COOKIEFILE] = "/dev/shm/http2mqtt_curl_cookies.tmp";
	
	if( strtolower($querytype) == "post" ) {
		$curlOptArr[CURLOPT_POST] = true;
		$curlOptArr[CURLOPT_POSTFIELDS] = $postData;
	} elseif ( strtolower($querytype) == "put" ) {
		$curlOptArr[CURLOPT_CUSTOMREQUEST] = 'PUT';
		$curlOptArr[CURLOPT_POSTFIELDS] = $postData;
	}

	$ch = curl_init();
	curl_setopt_array( $ch, $curlOptArr );
	
	$result=curl_exec ($ch);
	$status_code = curl_getinfo($ch, CURLINFO_HTTP_CODE);   //get status code
	unset($ch);
	
	$result = (string)$result;	// false if the request failed
	$jsonstr = isJson($result);
	$result = !empty($jsonstr) ? $jsonstr : (string)substr( $result, $start, $length );	// PHP 7: false if start is behind the end
	
	if( $result === '' ) {
		unset($dataset[$topic]);
	}
	else {
		$dataset[$topic] = $result;
	}
	
	$dataset["$topic/_httpstatus"] = $status_code;
	// Output data as json. The page may not be UTF-8, or may be cut within a character.
	echo json_encode( $dataset, JSON_UNESCAPED_UNICODE | JSON_INVALID_UTF8_SUBSTITUTE );
	
	// Thank you and good bye
	exit;

function isJson($string) {
	$string = trim($string);
	if( !preg_match( '/^[\[{]/', $string ) ) { 
        $string = substr($string, strpos($string, '('));
		$string = trim($string);
		$string = trim($string, ';');
		$string = trim($string,'()');
    }
	if( !preg_match( '/^[\[{]/', $string ) ) { 
		return false;
	}
	$jsonobj = json_decode($string);
	if( json_last_error() == JSON_ERROR_NONE ) {
		return json_encode( $jsonobj, JSON_UNESCAPED_UNICODE );
	}
	return false;
}