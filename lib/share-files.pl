#!/usr/bin/perl
# Replace files with APFS clones of identical ones (lib/compact.sh).
#
# usage: share-files.pl < PAIRS
#
# Each line of PAIRS is TARGET, CANDIDATE, SIZE and MODE (octal, special bits
# too), tab-separated; a target's candidates come together, best first. Each
# target becomes a clone of the first candidate that proves identical, and
# "FILES BYTES" shared is printed at the end.
#
# The clone is made beside TARGET, given TARGET's mode and times, and renamed
# over it only if it then matches TARGET in content and metadata: mode, owner,
# flags, link count, modification time, extended attributes but provenance,
# and no ACL on either, which the clone would not carry over. The rename is
# atomic, so TARGET is at every moment the old file or the verified clone;
# anything unexpected leaves it as it was. A run killed before its rename
# leaves only the clone, which the next run deletes.
#
# System calls, not cp, chmod, touch, stat, ls, xattr and cmp for each file:
# forking those took minutes for an environment's 4,000 files.
use strict;
use warnings;
use Fcntl qw(S_ISREG);

use constant {
  SYS_GETATTRLIST => 220,
  SYS_SETATTRLIST => 221,
  SYS_GETXATTR => 234,
  SYS_LISTXATTR => 240,
  SYS_CLONEFILEAT => 462,
  AT_FDCWD => -2,
  CLONE_NOFOLLOW => 0x1,
  FSOPT_NOFOLLOW => 0x1,
  XATTR_NOFOLLOW => 0x1,
  ATTR_CMN_MODTIME => 0x400,
  ATTR_CMN_ACCTIME => 0x1000,
  ATTR_CMN_FLAGS => 0x40000,
  ATTR_CMN_EXTENDED_SECURITY => 0x400000,
  ATTR_CMN_RETURNED_ATTRS => 0x80000000,
  SUFFIX => '.compacting',
  CHUNK => 1 << 20,
};

# struct attrlist: bitmapcount, reserved, then common, volume, directory,
# file and fork attributes.
sub attributes { pack('S S L L L L L', 5, 0, $_[0], 0, 0, 0, 0) }
my $TIMES = attributes(ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME);
my $SECURITY = attributes(ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_FLAGS | ATTR_CMN_EXTENDED_SECURITY);

# Modification and access time, as the two timespecs setattrlist takes.
sub times_of {
  my $path = shift;
  my $buffer = "\0" x 36;
  syscall(SYS_GETATTRLIST, $path, $TIMES, $buffer, length $buffer, FSOPT_NOFOLLOW) == 0 or return;
  return substr($buffer, 4, 32);
}

sub set_times {
  my ($path, $times) = @_;
  return syscall(SYS_SETATTRLIST, $path, $TIMES, $times, length $times, FSOPT_NOFOLLOW) == 0;
}

# "FLAGS ACL": the file's flags, and whether it has an access control list.
sub security {
  my $path = shift;
  my $buffer = "\0" x 4096;
  syscall(SYS_GETATTRLIST, $path, $SECURITY, $buffer, length $buffer, FSOPT_NOFOLLOW) == 0 or return;
  my ($length, $returned, $flags) = unpack('L L x16 L', $buffer);
  return "$flags " . (($returned & ATTR_CMN_EXTENDED_SECURITY) ? 1 : 0);
}

# Every extended attribute but provenance, which names the app that wrote the
# file rather than anything about its content, and which cannot be set.
sub extended_attributes {
  my $path = shift;
  my $size = syscall(SYS_LISTXATTR, $path, 0, 0, XATTR_NOFOLLOW);
  return if $size < 0;
  return '' if $size == 0;
  my $names = "\0" x $size;
  $size = syscall(SYS_LISTXATTR, $path, $names, $size, XATTR_NOFOLLOW);
  return if $size < 0;
  my @values;
  for my $name (sort grep { $_ ne '' && $_ ne 'com.apple.provenance' } split /\0/, substr($names, 0, $size)) {
    my $length = syscall(SYS_GETXATTR, $path, $name, 0, 0, 0, XATTR_NOFOLLOW);
    return if $length < 0;
    my $value = "\0" x $length;
    $length = syscall(SYS_GETXATTR, $path, $name, $value, $length, 0, XATTR_NOFOLLOW) if $length > 0;
    return if $length < 0;
    push @values, "$name=" . substr($value, 0, $length);
  }
  return join "\0", @values;
}

sub same_content {
  my ($first, $second) = @_;
  open(my $one, '<:raw', $first) or return 0;
  open(my $two, '<:raw', $second) or return 0;
  while (1) {
    my $read = sysread($one, my $first_chunk, CHUNK);
    my $other = sysread($two, my $second_chunk, CHUNK);
    return 0 unless defined $read && defined $other && $read == $other && $first_chunk eq $second_chunk;
    return 1 if $read == 0;
  }
}

# For the tests: killed between a clone and its rename.
sub crash_point {
  my $target = shift;
  my $pattern = $ENV{GAMEBEYOND_TEST_SHARE_KILL} // '';
  return if $pattern eq '' || !defined $ENV{GAMEBEYOND_DATA} || substr($target, -length $pattern) ne $pattern;
  kill 'KILL', $$;
}

sub share {
  my ($target, $candidate, $mode) = @_;
  my $temporary = $target;
  $temporary =~ s{([^/]*)$}{.$1};
  $temporary .= SUFFIX;
  my @target = lstat $target;
  my @candidate = lstat $candidate;
  return 0 unless @target && S_ISREG($target[2]) && @candidate && S_ISREG($candidate[2]);
  if (-e $temporary || -l $temporary) {
    unlink $temporary;
    return 0 if -e $temporary || -l $temporary;
  }
  syscall(SYS_CLONEFILEAT, AT_FDCWD, $candidate, AT_FDCWD, $temporary, CLONE_NOFOLLOW) == 0 or return 0;
  my $shared = 0;
  {
    my $times = times_of($target) // last;
    chmod(oct($mode), $temporary) or last;
    set_times($temporary, $times) or last;
    my @clone = lstat $temporary;
    @target = lstat $target;
    last unless @clone && @target;
    # mode, owner, group and link count
    last unless join(' ', @clone[2 .. 5]) eq join(' ', @target[2 .. 5]);
    last unless (times_of($temporary) // '') eq (times_of($target) // 'none');
    my $security = security($temporary) // last;
    last unless $security eq (security($target) // '') && $security =~ / 0$/;
    my $attributes = extended_attributes($temporary) // last;
    last unless $attributes eq (extended_attributes($target) // "\0none");
    last unless same_content($temporary, $target);
    crash_point($target);
    $shared = rename($temporary, $target) ? 1 : 0;
  }
  unlink $temporary unless $shared;
  return $shared;
}

my ($files, $bytes, $done) = (0, 0, '');
while (my $line = <STDIN>) {
  chomp $line;
  my ($target, $candidate, $size, $mode) = split /\t/, $line;
  next unless defined $mode && $target ne $done;
  next unless share($target, $candidate, $mode);
  $done = $target;
  $files++;
  $bytes += $size;
}
print "$files $bytes\n";
