#!/usr/bin/env perl
use strict;
use warnings;
use IO::Socket::INET;
use IPC::Open3;
use Symbol qw(gensym);
$| = 1;

sub read_exact {
  my ($fh, $length) = @_;
  my $data = '';
  while (length($data) < $length) {
    my $read = sysread($fh, my $chunk, $length - length($data));
    die "short VNC read\n" unless defined($read) && $read > 0;
    $data .= $chunk;
  }
  return $data;
}

sub write_all {
  my ($fh, $data) = @_;
  while (length($data)) {
    my $written = syswrite($fh, $data);
    die "VNC write failed\n" unless defined($written) && $written > 0;
    substr($data, 0, $written, '');
  }
}

sub send_key {
  my ($socket, $keysym, $down) = @_;
  write_all($socket, pack('C4 N', 4, $down ? 1 : 0, 0, 0, $keysym));
}

sub type_text {
  my ($socket, $text) = @_;
  for my $char (split //, $text) {
    my $keysym = $char eq "\n" ? 0xff0d : ord($char);
    send_key($socket, $keysym, 1);
    send_key($socket, $keysym, 0);
  }
}

sub reverse_bits {
  my ($value) = @_;
  my $result = 0;
  for (1 .. 8) {
    $result = ($result << 1) | ($value & 1);
    $value >>= 1;
  }
  return chr($result);
}

sub vnc_response {
  my ($challenge, $password) = @_;
  print STDERR "encrypting challenge\n";
  my $key = substr($password . ("\0" x 8), 0, 8);
  $key = join('', map { reverse_bits(ord($_)) } split //, $key);
  my $key_hex = unpack('H*', $key);
  my $stderr = gensym;
  my $pid = open3(my $stdin, my $stdout, $stderr,
    'openssl', 'enc', '-des-ecb', '-K', $key_hex, '-nopad',
    '-provider', 'default', '-provider', 'legacy');
  print {$stdin} $challenge;
  close $stdin;
  my $response = read_exact($stdout, 16);
  print STDERR "challenge encrypted\n";
  waitpid($pid, 0);
  return $response;
}

my ($host, $port, $output) = @ARGV;
my $password = $ENV{VNC_PASSWORD} // die "VNC_PASSWORD is required\n";
my $socket = IO::Socket::INET->new(PeerAddr => $host, PeerPort => $port, Proto => 'tcp')
  or die "VNC connect failed: $!\n";
$socket->autoflush(1);

my $server_version = read_exact($socket, 12);
print STDERR "server=$server_version";
write_all($socket, "RFB 003.008\n");
print STDERR "client version sent\n";
my $count = unpack('C', read_exact($socket, 1));
my @security = unpack('C*', read_exact($socket, $count));
print STDERR "security=@security\n";
if (grep { $_ == 2 } @security) {
  write_all($socket, "\x02");
  my $challenge = read_exact($socket, 16);
  print STDERR "challenge received\n";
  write_all($socket, vnc_response($challenge, $password));
}
elsif (grep { $_ == 1 } @security) {
  write_all($socket, "\x01");
}
else {
  die "No supported VNC security type\n";
}
my $auth = unpack('N', read_exact($socket, 4));
print STDERR "auth=$auth\n";
die "VNC authentication failed: $auth\n" unless $auth == 0;

write_all($socket, "\x01");
my $header = read_exact($socket, 24);
my ($width, $height, $name_length) = unpack('n2 x16 N', $header);
print STDERR "server-init=$width x $height name=$name_length\n";
read_exact($socket, $name_length);

write_all($socket, pack('C4 C4 n3 C6', 0, 0, 0, 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0, 0, 0, 0));
write_all($socket, pack('C2 n N', 2, 0, 1, 0));
if (defined $ENV{VNC_COMMAND}) {
  send_key($socket, 0xff0d, 1);
  send_key($socket, 0xff0d, 0);
  select undef, undef, undef, 0.7;
  type_text($socket, $ENV{VNC_COMMAND} . "\n");
  select undef, undef, undef, 2;
}
write_all($socket, pack('C2 n4', 3, 0, 0, 0, $width, $height));

my ($message_type, $rectangles);
while (1) {
  $message_type = unpack('C', read_exact($socket, 1));
  if ($message_type == 0) {
    $rectangles = unpack('x n', read_exact($socket, 3));
    last;
  }
  if ($message_type == 1) {
    my ($first, $colors) = unpack('x n n', read_exact($socket, 5));
    read_exact($socket, $colors * 6);
    next;
  }
  if ($message_type == 2) {
    next;
  }
  if ($message_type == 3) {
    my $length = unpack('x3 N', read_exact($socket, 7));
    read_exact($socket, $length);
    next;
  }
  die "unexpected VNC update type $message_type\n";
}
print STDERR "update header received\n";
die "empty VNC update\n" unless $rectangles > 0;
my $rectangle = read_exact($socket, 12);
my ($x, $y, $rect_width, $rect_height, $encoding) = unpack('n4 l>', $rectangle);
die "unexpected VNC encoding $encoding\n" unless $encoding == 0;
my $pixels = read_exact($socket, $rect_width * $rect_height * 4);
open my $ppm, '>', $output or die "cannot write $output: $!\n";
binmode $ppm;
print {$ppm} "P6\n$rect_width $rect_height\n255\n";
for (my $offset = 0; $offset < length($pixels); $offset += 4) {
  print {$ppm} substr($pixels, $offset + 2, 1), substr($pixels, $offset + 1, 1), substr($pixels, $offset, 1);
}
close $ppm;
print "$width x $height captured to $output\n";
