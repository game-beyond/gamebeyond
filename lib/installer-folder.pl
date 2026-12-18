#!/usr/bin/perl
# Mirror an installer's folder into C:\Games with Windows-safe names.
#
# usage: installer-folder.pl SOURCE GAMES LABEL FALLBACK RECORD DATA_ROOT ENVIRONMENTS LIMIT
#
# Prints the folder's name under GAMES: LABEL made usable on Windows, with
# " Setup" after it, and a new one when what an earlier installer left there
# would stand in for a file of this one. Not LABEL itself: that is the title an
# installer names its own folder after (FitGirl's C:\Games\<title>), and one
# installed into the links, then cleaned up, deleted them. Every folder and link is written to RECORD before it is made,
# as `d PATH` or `l PATH` relative to GAMES' parent, so a build that fails or
# is killed partway is undone like a finished one. Perl, not a shell loop: a
# folder such as Downloads holds thousands of entries.
use strict;
use warnings;
use Cwd ();
use Encode ();

sub fail {
  print STDERR @_, "\n";
  exit 1;
}

@ARGV == 8 or fail("usage: installer-folder.pl SOURCE GAMES LABEL FALLBACK RECORD DATA_ROOT ENVIRONMENTS LIMIT");
my ($source, $games, $label, $fallback, $record, $data_root, $environments, $limit) = @ARGV;

sub resolve { Cwd::realpath($_[0]) // $_[0] }

$source = resolve($source);
my %devices = map { $_ => 1 } qw(CON PRN AUX NUL CONIN$ CONOUT$), map { my $port = $_; map { "$port$_" } 0 .. 9 } qw(COM LPT);

# Characters Windows refuses, a trailing dot or space, a device name (with any
# extension) and a name too long to build paths under.
sub usable {
  my ($name, $length) = (Encode::decode('UTF-8', $_[0]), $_[1]);
  $name =~ s/[\\\/:*?"<>|\x00-\x1f]//g;
  $name = substr($name, 0, $length);
  $name =~ s/[. ]+\z//;
  my ($base) = split(/\./, $name, 2);
  $base = '' unless defined $base;
  $base =~ s/ +\z//;
  $name = "Game $name" if $devices{uc $base};
  return Encode::encode('UTF-8', $name);
}

my %excluded = map { resolve($_) => 1 } $data_root, $games;
if (opendir(my $directory, $environments)) {
  $excluded{resolve("$environments/$_")} = 1 for grep { /\.app\z/ && !/^\./ } readdir $directory;
  closedir $directory;
}

# A name Windows cannot hold is of no use to the installer, and a line break
# would split the record.
sub wanted { $_[0] !~ /^\./ && $_[0] !~ /[\x00-\x1f]/ }

sub exists_at { -l $_[0] || -e _ }

# [folders, files] below SOURCE, relative to it; undef when there are more than
# LIMIT of them. Only the files at the top when TOP_ONLY.
sub listing {
  my ($top_only) = @_;
  my (@folders, @files, @pending);
  @pending = ('');
  while (@pending) {
    my $relative = shift @pending;
    my $path = $relative eq '' ? $source : "$source/$relative";
    opendir(my $handle, $path) or next;
    my @entries = sort grep { $_ ne '.' && $_ ne '..' } readdir $handle;
    closedir $handle;
    my (@subfolders, @names);
    for my $entry (@entries) {
      -d "$path/$entry" ? push(@subfolders, $entry) : push(@names, $entry);
    }
    # a linked folder is left out: mirroring it would reach outside
    @subfolders = $top_only ? () : grep {
      wanted($_) && !-l "$path/$_" && !$excluded{"$path/$_"} && -r "$path/$_" && -x "$path/$_"
    } @subfolders;
    my @prefixed = map { $relative eq '' ? $_ : "$relative/$_" } @subfolders;
    push @folders, @prefixed;
    push @files, map { $relative eq '' ? $_ : "$relative/$_" } grep { wanted($_) && -e "$path/$_" } @names;
    return undef if !$top_only && @folders + @files > $limit;
    unshift @pending, @prefixed;
  }
  return [\@folders, \@files];
}

my $home = resolve($ENV{HOME} // (getpwuid($<))[7]);
sub mount_point {
  my @entry = lstat($_[0]);
  my @parent = lstat("$_[0]/..");
  return @entry && @parent && !-l $_[0] && ($entry[0] != $parent[0] || $entry[1] == $parent[1]);
}
my $broad = $source eq $home || mount_point($source);
my $mirrored = $broad ? undef : listing(0);
my ($folders, $files) = @{ $mirrored || listing(1) };

sub clean {
  my ($folder) = @_;
  for my $entry ('', @$folders) {
    my $path = "$folder/$entry";
    return 0 if exists_at($path) && !-d $path;
  }
  return !grep { exists_at("$folder/$_") } @$files;
}

# by length, not truth: a name of "0" is a name
my $suffix = ' Setup';
my $name = usable($label, 64 - length $suffix);
$name = usable($fallback, 64 - length $suffix) unless length $name;
$name .= $suffix;
my ($candidate, $number) = ($name, 1);
until (clean("$games/$candidate")) {
  $number++;
  $candidate = "$name $number";
}
my $folder = "$games/$candidate";
(my $drive = $games) =~ s{/[^/]*\z}{};

sub relative { my $path = shift; $path =~ s{^\Q$drive\E/}{}; return $path }

open(my $log, '>', $record) or fail($!);
select((select($log), $| = 1)[0]);
for my $path ($games, $folder, map { "$folder/$_" } @$folders) {
  next if exists_at($path);
  print $log 'd ', relative($path), "\n";
  mkdir($path) or fail("$path: $!");
}
for my $entry (@$files) {
  my $path = "$folder/$entry";
  print $log 'l ', relative($path), "\n";
  symlink("$source/$entry", $path) or fail("$path: $!");
}
close $log;

print STDERR "$source holds too much to mirror; only the files beside the installer are in C:\\Games\\$candidate.\n"
  unless $mirrored;
print "$candidate\n";
