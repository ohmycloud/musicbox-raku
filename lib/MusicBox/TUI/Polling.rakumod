use v6.d;
unit module MusicBox::TUI::Polling;

# A failed background request returns Nil from try. Keep it in a scalar before
# checking the shape, so it never becomes an invalid hash initializer.
sub status-result(&request --> Hash) is export {
    my $response = try request();
    $response ~~ Associative && $response<state>.defined
        ?? { poll => $response }
        !! { poll-error => True }
}

sub login-result(&request --> Hash) is export {
    my $response = try request();
    { login-status => $response ~~ Associative ?? ($response<code> // 0) !! 0 }
}

sub command-result(&request --> Hash) is export {
    my $response = request();
    my %result = notice => '已执行';
    %result<command-status> = $response if $response ~~ Associative && $response<state>.defined;
    %result
}
