use v6.d;
need MusicBox;
unit module Netease::MusicBox;

our constant VERSION is export = MusicBox::VERSION;

=begin pod

=head1 NAME

Netease::MusicBox - NetEase MusicBox terminal player in Raku

=head1 SYNOPSIS

    use Netease::MusicBox;
    say VERSION;

Run C<musicbox> to open the terminal player. See README.md for installation,
authentication, playback commands and configuration. The implementation modules
remain available under C<MusicBox::*> and C<NeteaseMusic>.

=end pod
