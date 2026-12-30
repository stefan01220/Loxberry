#!/usr/bin/perl
use warnings;
use strict;
use Carp;
use HTML::Entities;


package LoxBerry::LoxoneTemplateBuilder;

our $VERSION = "2.0.0.8";
our $DEBUG = 0;

if ($DEBUG) {
	print STDERR "LoxBerry::LoxoneTemplateBuilder: Developer warning - DEBUG mode is enabled in module\n" if ($DEBUG);
}

# Virtual HTTP Input
sub VirtualInHttp 
{

	my $class = shift;
	if (@_ % 2) {
		Carp::croak "Illegal parameter list has odd number of values\n" . join("\n", @_) . "\n";
	}
	my %params = @_;
	
	my $self = { 
				Title => $params{Title},
				Comment => _v($params{Comment}, ""),
				Address => _v($params{Address}, ""),
				PollingTime => _v($params{PollingTime}, "60"),
				_type => 'VirtualInHttp'
	};
	
	bless $self, $class;

	$self->{VirtualInHttpCmd} = ( );
	
	return $self;

}

# Virtual HTTP Input Command
sub VirtualInHttpCmd
{
	my $self = shift;
	
	print STDERR "VirtualInHttpCmd: Number of parameters: " . @_ . "\n" if ($DEBUG);
	if(@_ == 1) {
		my $elementnr = shift;
		# 1-based, like delete()
		return undef if ( !defined $elementnr or $elementnr !~ /^\d+$/ or $elementnr < 1 );
		return $self->{VirtualInHttpCmd}[$elementnr-1];
	}
	
	if (@_ % 2) {
		Carp::croak "Illegal parameter list has odd number of values\n" . join("\n", @_) . "\n";
	}
	
	if( $self->{_type} ne "VirtualInHttp" ) {
		Carp::croak "Call of VirtualInHttpCmd does not fit to class type " . $self->{_type};
	}
	
	my %params = @_;

	my %VICmd = ( 
				_deleted => undef,
				Title => $params{Title},
				Comment => _v($params{Comment}, ""),
				Check => _v($params{Check}, ""),
				Signed => ( defined $params{Signed} and !is_enabled($params{Signed}) ) ? "false" : "true",
				Analog => ( defined $params{Analog} and !is_enabled($params{Analog}) ) ? "false" : "true",
				SourceValLow => _v($params{SourceValLow}, "0"),
				DestValLow => _v($params{DestValLow}, "0"),
				SourceValHigh => _v($params{SourceValHigh}, "100"),
				DestValHigh => _v($params{DestValHigh}, "100"),
				DefVal => _v($params{DefVal}, "0"),
				MinVal => _v($params{MinVal}, "-2147483647"),
				MaxVal => _v($params{MaxVal}, "2147483647")
	);

	push @{$self->{VirtualInHttpCmd}}, \%VICmd;

	return @{$self->{VirtualInHttpCmd}};

}

# Virtual UDP Input
sub VirtualInUdp
{

	my $class = shift;
	if (@_ % 2) {
		Carp::croak "Illegal parameter list has odd number of values\n" . join("\n", @_) . "\n";
	}
	my %params = @_;
	
	my $self = { 
				Title => $params{Title},
				Comment => _v($params{Comment}, ""),
				Address => _v($params{Address}, ""),
				Port => _v($params{Port}, ""),
				_type => 'VirtualInUdp'
	};
	
	bless $self, $class;

	$self->{VirtualInUdp} = ( );
	
	return $self;

}

# Virtual UDP Input Command
sub VirtualInUdpCmd
{
	my $self = shift;
	
	print STDERR "VirtualInUdpCmd: Number of parameters: " . @_ . "\n" if ($DEBUG);
	if(@_ == 1) {
		my $elementnr = shift;
		# 1-based, like delete()
		return undef if ( !defined $elementnr or $elementnr !~ /^\d+$/ or $elementnr < 1 );
		return $self->{VirtualInUdpCmd}[$elementnr-1];
	}
	
	if (@_ % 2) {
		Carp::croak "Illegal parameter list has odd number of values\n" . join("\n", @_) . "\n";
	}
	
	if( $self->{_type} ne "VirtualInUdp" ) {
		Carp::croak "Call of VirtualInUdpCmd does not fit to class type " . $self->{_type};
	}

	my %params = @_;

	my %VICmd = ( 
				_deleted => undef,
				Title => $params{Title},
				Comment => _v($params{Comment}, ""),
				Address => _v($params{Address}, ""),
				Check => _v($params{Check}, ""),
				Signed => ( defined $params{Signed} and !is_enabled($params{Signed}) ) ? "false" : "true",
				Analog => ( defined $params{Analog} and !is_enabled($params{Analog}) ) ? "false" : "true",
				SourceValLow => _v($params{SourceValLow}, "0"),
				DestValLow => _v($params{DestValLow}, "0"),
				SourceValHigh => _v($params{SourceValHigh}, "100"),
				DestValHigh => _v($params{DestValHigh}, "100"),
				DefVal => _v($params{DefVal}, "0"),
				MinVal => _v($params{MinVal}, "-2147483647"),
				MaxVal => _v($params{MaxVal}, "2147483647")
	);

	push @{$self->{VirtualInUdpCmd}}, \%VICmd;

	return @{$self->{VirtualInUdpCmd}};

}

# Virtual Output
sub VirtualOut
{

	my $class = shift;
	if (@_ % 2) {
		Carp::croak "Illegal parameter list has odd number of values\n" . join("\n", @_) . "\n";
	}
	my %params = @_;
	
	my $self = { 
				Title => $params{Title},
				Comment => _v($params{Comment}, ""),
				Address => _v($params{Address}, ""),
				CmdInit => _v($params{CmdInit}, ""),
				CloseAfterSend => ( defined $params{CloseAfterSend} and !is_enabled($params{CloseAfterSend}) ) ? "false" : "true",
				CmdSep => _v($params{CmdSep}, ""),
				_type => 'VirtualOut'
	};
	
	bless $self, $class;
	$self->{VirtualOut} = ( );
	return $self;

}

# Virtual Output Command
sub VirtualOutCmd
{
	my $self = shift;
	
	print STDERR "VirtualOutCmd: Number of parameters: " . @_ . "\n" if ($DEBUG);
	if(@_ == 1) {
		my $elementnr = shift;
		# 1-based, like delete()
		return undef if ( !defined $elementnr or $elementnr !~ /^\d+$/ or $elementnr < 1 );
		return $self->{VirtualOutCmd}[$elementnr-1];
	}
	
	if (@_ % 2) {
		Carp::croak "Illegal parameter list has odd number of values\n" . join("\n", @_) . "\n";
	}
	
	if( $self->{_type} ne "VirtualOut" ) {
		Carp::croak "Call of VirtualOutCmd does not fit to class type " . $self->{_type};
	}
	
	my %params = @_;

	my %VICmd = ( 
				_deleted => undef,
				ID => undef,
				Title => $params{Title},
				Comment => _v($params{Comment}, ""),
				CmdOnMethod => _v($params{CmdOnMethod}, "GET"),
				CmdOn => _v($params{CmdOn}, ""),
				CmdOnHTTP => _v($params{CmdOnHTTP}, ""),
				CmdOnPost => _v($params{CmdOnPost}, ""),
				CmdOffMethod => _v($params{CmdOffMethod}, "GET"),
				CmdOff => _v($params{CmdOff}, ""),
				CmdOffHTTP => _v($params{CmdOffHTTP}, ""),
				CmdOffPost => _v($params{CmdOffPost}, ""),
				Analog => is_enabled($params{Analog}) ? "true" : "false",
				Repeat => _v($params{Repeat}, "0"),
				RepeatRate => _v($params{RepeatRate}, "0"),
	);

	push @{$self->{VirtualOutCmd}}, \%VICmd;

	return @{$self->{VirtualOutCmd}};

}

sub output
{
	my $self = shift;
	my $crlf = "\r\n";
	my $o;

	if($self->{_type} eq 'VirtualInHttp') {

		$o .= '<?xml version="1.0" encoding="utf-8"?>'.$crlf;

		$o .= '<VirtualInHttp ';
		$o .= 'Title="'._enc($self->{Title}).'" ';
		$o .= 'Comment="'._enc($self->{Comment}).'" ';
		$o .= 'Address="'._enc($self->{Address}).'" ';
		$o .= 'PollingTime="'.$self->{PollingTime}.'"';
		$o .= '>'.$crlf;
		
		foreach my $VIcmd ( @{$self->{VirtualInHttpCmd}} ) {
			next if $VIcmd->{_deleted};
			
			$o .= "\t".'<VirtualInHttpCmd ';
			$o .= 'Title="'._enc($VIcmd->{Title}).'" ';
			$o .= 'Comment="'._enc($VIcmd->{Comment}).'" ';
			$o .= 'Check="'._enc($VIcmd->{Check}).'" ';
			$o .= 'Signed="'.$VIcmd->{Signed}.'" ';
			$o .= 'Analog="'.$VIcmd->{Analog}.'" ';
			$o .= 'SourceValLow="'.$VIcmd->{SourceValLow}.'" ';
			$o .= 'DestValLow="'.$VIcmd->{DestValLow}.'" ';
			$o .= 'SourceValHigh="'.$VIcmd->{SourceValHigh}.'" ';
			$o .= 'DestValHigh="'.$VIcmd->{DestValHigh}.'" ';
			$o .= 'DefVal="'.$VIcmd->{DefVal}.'" ';
			$o .= 'MinVal="'.$VIcmd->{MinVal}.'" ';
			$o .= 'MaxVal="'.$VIcmd->{MaxVal}.'"';
			$o .= '/>'.$crlf;
		}
		
		$o .= '</VirtualInHttp>'.$crlf;
	}
	
	elsif($self->{_type} eq 'VirtualInUdp') {

		$o .= '<?xml version="1.0" encoding="utf-8"?>'.$crlf;

		$o .= '<VirtualInUdp ';
		$o .= 'Title="'._enc($self->{Title}).'" ';
		$o .= 'Comment="'._enc($self->{Comment}).'" ';
		$o .= 'Address="'._enc($self->{Address}).'" ';
		$o .= 'Port="'._enc($self->{Port}).'" ';
		$o .= '>'.$crlf;
		
		foreach my $VIcmd ( @{$self->{VirtualInUdpCmd}} ) {
			next if $VIcmd->{_deleted};
			
			$o .= "\t".'<VirtualInUdpCmd ';
			$o .= 'Title="'._enc($VIcmd->{Title}).'" ';
			$o .= 'Comment="'._enc($VIcmd->{Comment}).'" ';
			$o .= 'Address="'._enc($VIcmd->{Address}).'" ';
			$o .= 'Check="'._enc($VIcmd->{Check}).'" ';
			$o .= 'Signed="'.$VIcmd->{Signed}.'" ';
			$o .= 'Analog="'.$VIcmd->{Analog}.'" ';
			$o .= 'SourceValLow="'.$VIcmd->{SourceValLow}.'" ';
			$o .= 'DestValLow="'.$VIcmd->{DestValLow}.'" ';
			$o .= 'SourceValHigh="'.$VIcmd->{SourceValHigh}.'" ';
			$o .= 'DestValHigh="'.$VIcmd->{DestValHigh}.'" ';
			$o .= 'DefVal="'.$VIcmd->{DefVal}.'" ';
			$o .= 'MinVal="'.$VIcmd->{MinVal}.'" ';
			$o .= 'MaxVal="'.$VIcmd->{MaxVal}.'"';
			$o .= '/>'.$crlf;
		}
		
		$o .= '</VirtualInUdp>'.$crlf;
	}
	
		elsif($self->{_type} eq 'VirtualOut') {

		$o .= '<?xml version="1.0" encoding="utf-8"?>'.$crlf;

		$o .= '<VirtualOut ';
		$o .= 'Title="'._enc($self->{Title}).'" ';
		$o .= 'Comment="'._enc($self->{Comment}).'" ';
		$o .= 'Address="'._enc($self->{Address}).'" ';
		$o .= 'CmdInit="'._enc($self->{CmdInit}).'" ';
		$o .= 'CloseAfterSend="'.$self->{CloseAfterSend}.'" ';
		$o .= 'CmdSep="'._enc($self->{CmdSep}).'" ';
		$o .= '>'.$crlf;
		
		my $id = 0;
		foreach my $VIcmd ( @{$self->{VirtualOutCmd}} ) {
			next if $VIcmd->{_deleted};
			$id++;
			$o .= "\t".'<VirtualOutCmd ';
			$o .= 'ID="'.$id.'" ';
			$o .= 'Title="'._enc($VIcmd->{Title}).'" ';
			$o .= 'Comment="'._enc($VIcmd->{Comment}).'" ';
			$o .= 'CmdOnMethod="'.uc($VIcmd->{CmdOnMethod}).'" ';
			$o .= 'CmdOn="'._enc($VIcmd->{CmdOn}).'" ';
			$o .= 'CmdOnHTTP="'._enc($VIcmd->{CmdOnHTTP}).'" ';
			$o .= 'CmdOnPost="'._enc($VIcmd->{CmdOnPost}).'" ';
			$o .= 'CmdOffMethod="'.uc($VIcmd->{CmdOffMethod}).'" ';
			$o .= 'CmdOff="'._enc($VIcmd->{CmdOff}).'" ';
			$o .= 'CmdOffHTTP="'._enc($VIcmd->{CmdOffHTTP}).'" ';
			$o .= 'CmdOffPost="'._enc($VIcmd->{CmdOffPost}).'" ';
			$o .= 'Analog="'.$VIcmd->{Analog}.'" ';
			$o .= 'Repeat="'.$VIcmd->{Repeat}.'" ';
			$o .= 'RepeatRate="'.$VIcmd->{RepeatRate}.'"';
			$o .= '/>'.$crlf;
		}
		
		$o .= '</VirtualOut>'.$crlf;
	}
	
	return $o;

}

sub htmltable
{
	my $self = shift;
	my $crlf = "\r\n";
	my $o;
	
	$o .= '<div class="templatebuilder_table" style="display:table;width:100%;">'.$crlf;
	
	
	if($self->{_type} eq 'VirtualInHttp') {
		$o .= '	<div class="templatebuilder_body" style="display:table-row-group">'.$crlf;
		$o .= '		<div class="templatebuilder_row" style="display:table-row">'.$crlf;
		$o .= "			"._enc($self->{Title}).$crlf;
		$o .= '		</div>'.$crlf;
		$o .= '	</div>'.$crlf;
		
		foreach my $VIcmd ( @{$self->{VirtualInHttpCmd}} ) {
			next if $VIcmd->{_deleted};
		
			$o .= '	<div class="templatebuilder_body" style="display:table-row-group">'.$crlf;
			$o .= '		<div class="templatebuilder_row templatebuilder_row_name" style="display:table-row">'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Title}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Comment}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Check}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '		</div>'.$crlf;
			$o .= '	</div>'.$crlf;
			
		}
	}

	if($self->{_type} eq 'VirtualInUdp') {
		$o .= '	<div class="templatebuilder_body" style="display:table-row-group">'.$crlf;
		$o .= '		<div class="templatebuilder_row" style="display:table-row">'.$crlf;
		$o .= "			"._enc($self->{Title}).$crlf;
		$o .= '		</div>'.$crlf;
		$o .= '		<div class="templatebuilder_row" style="display:table-row">'.$crlf;
		$o .= "			"._enc($self->{Address}).$crlf;
		$o .= '		</div>'.$crlf;
		$o .= '		<div class="templatebuilder_row" style="display:table-row">'.$crlf;
		$o .= "			"._enc($self->{Port}).$crlf;
		$o .= '		</div>'.$crlf;
		$o .= '	</div>'.$crlf;
		
		foreach my $VIcmd ( @{$self->{VirtualInUdpCmd}} ) {
			next if $VIcmd->{_deleted};
		
			$o .= '	<div class="templatebuilder_body" style="display:table-row-group">'.$crlf;
			$o .= '		<div class="templatebuilder_row templatebuilder_row_name" style="display:table-row">'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Title}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Comment}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Check}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '		</div>'.$crlf;
			$o .= '	</div>'.$crlf;
			
		}
	}
	
	if($self->{_type} eq 'VirtualOut') {
		$o .= '	<div class="templatebuilder_body" style="display:table-row-group">'.$crlf;
		$o .= '		<div class="templatebuilder_row" style="display:table-row">'.$crlf;
		$o .= "			"._enc($self->{Title}).$crlf;
		$o .= '		</div>'.$crlf;
		$o .= '		<div class="templatebuilder_row" style="display:table-row">'.$crlf;
		$o .= "			"._enc($self->{Address}).$crlf;
		$o .= '		</div>'.$crlf;
		$o .= '	</div>'.$crlf;
		
		foreach my $VIcmd ( @{$self->{VirtualOutCmd}} ) {
			next if $VIcmd->{_deleted};
		
			$o .= '	<div class="templatebuilder_body" style="display:table-row-group">'.$crlf;
			$o .= '		<div class="templatebuilder_row templatebuilder_row_name" style="display:table-row">'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Title}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{Comment}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '			<div class="templatebuilder_cell" style="display:table-cell;">'.$crlf;
			$o .= "				"._enc($VIcmd->{CmdOnHTTP}).$crlf;
			$o .= '			</div>'.$crlf;
			$o .= '		</div>'.$crlf;
			$o .= '	</div>'.$crlf;
			
		}
	}
	
	$o .= '</div>'.$crlf;

	return $o;

}




sub delete 
{
	my $self = shift;
	
	if(@_ != 1) {
		Carp::croak "Delete needs exactly one parameter, the index of the element to delete";
	}
	
	my $elementnr = shift;
	$elementnr--;
	return 0 if ($elementnr < 0);

	if($self->{_type} eq 'VirtualInHttp') {
		if( defined $self->{VirtualInHttpCmd}[$elementnr] ) {
			$self->{VirtualInHttpCmd}[$elementnr]->{_deleted} = 1;
			return 1;
		}
	}

	elsif($self->{_type} eq 'VirtualInUdp') {
		if( defined $self->{VirtualInUdpCmd}[$elementnr] ) {
			$self->{VirtualInUdpCmd}[$elementnr]->{_deleted} = 1;
			return 1;
		}
	}
	
	elsif($self->{_type} eq 'VirtualOut') {
		if( defined $self->{VirtualOutCmd}[$elementnr] ) {
			$self->{VirtualOutCmd}[$elementnr]->{_deleted} = 1;
			return 1;
		}
	}
	return 0;
}






####################################################
# _v - the given value, or the default if none was given.
# 0 and "0" are values (MinVal => 0, CmdOn => "0"), only
# undef and "" fall back to the default.
####################################################
sub _v
{
	my ($value, $default) = @_;
	return ( defined $value and $value ne "" ) ? $value : $default;
}

####################################################
# _enc - escape a text for the XML template and for htmltable().
# Everything outside ASCII becomes a numeric reference (&#xFC;):
# named ones like &uuml; exist in HTML only, XML parsers reject them.
# The text may be a decoded string or UTF-8 bytes, plugins use both.
####################################################
sub _enc
{
	my ($text) = @_;
	return "" if ( !defined $text );
	# Fails and leaves $text as it is, if these are not UTF-8 bytes
	utf8::decode($text) if ( $text !~ /[^\x00-\xFF]/ );
	$text = HTML::Entities::encode_entities($text, q{<>&"'});
	$text =~ s/([^\x00-\x7E])/sprintf('&#x%X;', ord($1))/ge;
	return $text;
}

####################################################
# is_enabled - tries to detect if a string says 'True'
####################################################
sub is_enabled
{ 
	my ($text) = @_;
	return undef if (!$text);
	$text =~ s/^\s+|\s+$//g;
	$text = lc $text;
	if ($text eq "true") { return 1;}
	if ($text eq "yes") { return 1;}
	if ($text eq "on") { return 1;}
	if ($text eq "enabled") { return 1;}
	if ($text eq "enable") { return 1;}
	if ($text eq "1") { return 1;}
	if ($text eq "check") { return 1;}
	if ($text eq "checked") { return 1;}
	if ($text eq "select") { return 1;}
	if ($text eq "selected") { return 1;}
	return undef;
}

#####################################################
# Finally 1; ########################################
#####################################################
1;
