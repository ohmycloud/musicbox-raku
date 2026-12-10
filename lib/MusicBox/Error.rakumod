use v6.d;
unit class MusicBox::Error is Exception;
has Str $.type = 'api_error';
has Str $.message = '操作失败';
has Str $.hint = '';
method exit-code() {
    { invalid_args => 2, not_logged_in => 3, daemon_not_running => 4,
      not_supported => 5, confirmation_required => 10 }{$!type} // 1
}
method envelope() {
    { ok => False, error => { type => $!type, message => $!message,
        |($!hint.chars ?? (hint => $!hint,) !! ()) } }
}
