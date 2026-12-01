#!/usr/bin/perl
# Extract a Windows executable's icon as an .ico file.
#
# usage: pe-icon.pl EXE OUT.ico
#
# Reads the PE resource tree: the first RT_GROUP_ICON names its RT_ICON
# members, and an .ico is that directory with the images appended. macOS reads
# .ico natively, so nothing is converted. Only the headers and resources are
# read, since a game's executable can be hundreds of megabytes.
#
# Exits 0 with the icon written, 2 for a file read in full that carries none,
# and 1 when it could not be read, such as one cut short mid-download.
use strict;
use warnings;

my ($RT_ICON, $RT_GROUP_ICON, $MAX_DEPTH) = (3, 14, 900);

sub fail {
  my ($message, $status) = @_;
  print STDERR "pe-icon: $message\n";
  exit($status || 1);
}

sub no_icon { fail($_[0], 2) }

@ARGV == 2 or fail('usage: pe-icon.pl EXE OUT.ico');
my ($program, $output) = @ARGV;
open(my $handle, '<:raw', $program) or fail('cannot open the file');
my $size = -s $handle;
$size or fail('cannot map the file');

sub bytes {
  my ($offset, $length) = @_;
  $offset >= 0 && $offset + $length <= $size or fail('cut short');
  sysseek($handle, $offset, 0) or fail('cut short');
  my $read = sysread($handle, my $buffer, $length);
  defined $read && $read == $length or fail('cut short');
  return $buffer;
}

sub word { unpack('v', bytes($_[0], 2)) }
sub dword { unpack('V', bytes($_[0], 4)) }

no_icon('not a Windows executable') if $size >= 2 && bytes(0, 2) ne 'MZ';
fail('cut short') if $size < 0x40;
my $pe = dword(0x3C);
fail('cut short') if $size < $pe + 4;
no_icon('not a PE image') if bytes($pe, 4) ne "PE\0\0";

my $sections = word($pe + 6);
my $optional_size = word($pe + 20);
my $optional = $pe + 24;
my $directories = $optional + (word($optional) == 0x20B ? 0x70 : 0x60);
my $resource_rva = dword($directories + 16);
no_icon('no resources') unless $resource_rva;

my $table = $optional + $optional_size;
my @mapping;
for my $index (0 .. $sections - 1) {
  my ($virtual_size, $virtual_address, $raw_size, $raw_pointer) =
    unpack('V4', bytes($table + $index * 40 + 8, 16));
  push @mapping, [$virtual_address, ($virtual_size > $raw_size ? $virtual_size : $raw_size), $raw_pointer];
}

sub offset {
  my ($rva) = @_;
  for my $section (@mapping) {
    my ($address, $length, $pointer) = @$section;
    return $pointer + ($rva - $address) if $address <= $rva && $rva < $address + $length;
  }
  fail('resource address outside every section');
}

my $root = offset($resource_rva);

sub entry_count {
  my ($named, $ids) = unpack('vv', bytes($_[0] + 12, 4));
  return $named + $ids;
}

# (id, child offset, is a directory) of one entry of a resource directory
sub entry {
  my ($directory, $index) = @_;
  my ($name, $child) = unpack('VV', bytes($directory + 16 + $index * 8, 8));
  return ($name & 0x7FFFFFFF, $child & 0x7FFFFFFF, ($child & 0x80000000) ? 1 : 0);
}

sub first_leaf {
  my ($directory) = @_;
  for (1 .. $MAX_DEPTH) {
    entry_count($directory) or fail('empty resource directory');
    my (undef, $child, $is_directory) = entry($directory, 0);
    return $root + $child unless $is_directory;
    $directory = $root + $child;
  }
  fail('resource tree too deep');
}

sub leaf_data {
  my ($rva, $length) = unpack('VV', bytes($_[0], 8));
  return bytes(offset($rva), $length);
}

my (%types, %icons);
for my $index (0 .. entry_count($root) - 1) {
  my ($name, $child, $is_directory) = entry($root, $index);
  $types{$name} = $root + $child if $is_directory;
}
exists $types{$RT_ICON} && exists $types{$RT_GROUP_ICON} or no_icon('no icon');
for my $index (0 .. entry_count($types{$RT_ICON}) - 1) {
  my ($name, $child) = entry($types{$RT_ICON}, $index);
  $icons{$name} = $root + $child;
}

my $group = leaf_data(first_leaf($types{$RT_GROUP_ICON}));
length($group) >= 6 or fail('cut short');
my $count = unpack('v', substr($group, 4, 2));

my $directory = pack('vvv', 0, 1, $count);
my $images = '';
my $image_offset = 6 + $count * 16;
for my $index (0 .. $count - 1) {
  my $entry = substr($group, 6 + $index * 14, 14);
  length($entry) == 14 or fail('cut short');
  my $icon_id = unpack('v', substr($entry, 12, 2));
  exists $icons{$icon_id} or fail("icon $icon_id missing");
  my $image = leaf_data(first_leaf($icons{$icon_id}));
  $directory .= substr($entry, 0, 12) . pack('V', $image_offset);
  $images .= $image;
  $image_offset += length($image);
}

open(my $out, '>:raw', $output) or fail('cannot write the icon');
print $out $directory, $images;
close($out) or fail('cannot write the icon');
