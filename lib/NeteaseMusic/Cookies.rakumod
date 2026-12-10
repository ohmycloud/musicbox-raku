use v6.d;
use DateTime::Parse;
use MusicBox::Config;
use MusicBox::Store;
unit class NeteaseMusic::Cookies;
my Lock $cookie-lock .= new;
has MusicBox::Config $.config .= new;
has %.entries;
method path() { $!config.home.add('cookie.txt') }
method load() {
    %!entries = ();
    return self unless self.path.f;
    for self.path.lines -> $line is copy {
        $line ~~ s/^ '#HttpOnly_' //;
        next if $line.starts-with('#') || !$line.trim.chars;
        my @v = $line.split("\t", 7);
        next unless @v.elems == 7 && @v[4] ~~ /^ \d+ $/;
        next if @v[4].Int > 0 && @v[4].Int <= DateTime.now.posix;
        my %e = domain => @v[0], subdomains => @v[1] eq 'TRUE', path => @v[2],
            secure => @v[3] eq 'TRUE', expires => @v[4].Int, name => @v[5], value => @v[6];
        %!entries{self!key(%e)} = %e;
    }
    self
}
method !key(%e) { (%e<domain>, %e<path>, %e<name>).join("\t") }
method value(Str $name --> Str) {
    (%!entries.values.first({ .<name> eq $name }) // {})<value> // ''
}
method header(Str $host = 'music.163.com', Str $path = '/', Bool :$secure = True --> Str) {
    %!entries.values.grep(-> %e {
        my $domain = %e<domain>.subst(/^ '.'/, '');
        ($host eq $domain || (%e<subdomains> && $host.ends-with(".$domain"))) &&
            ($path eq %e<path> || $path.starts-with(%e<path>.ends-with('/') ?? %e<path> !! %e<path> ~ '/')) &&
            (!%e<secure> || $secure) && (!%e<expires> || %e<expires> > DateTime.now.posix)
    }).sort(*.<name>).map({ "{.<name>}={.<value>}" }).join('; ')
}
method set(Str $name, Str() $value, :$domain = '.music.163.com', :$path = '/', :$secure = False, :$expires = 0) {
    die 'Invalid cookie' if ($name ~ $value) ~~ /<[\r\n\t]>/;
    my %e = :$name, :$value, :$domain, :$path, :$secure, :$expires, subdomains => $domain.starts-with('.');
    %!entries{self!key(%e)} = %e;
}
method absorb(Str $line, Str :$host = 'music.163.com') {
    my @parts = $line.split(';')».trim;
    my ($name, $value) = @parts.shift.split('=', 2);
    return unless $name.defined && $value.defined;
    my %attrs = @parts.map({ my ($k, $v) = .split('=', 2); $k.lc => ($v // True) });
    my $domain = (%attrs<domain> // $host).Str.lc;
    my $bare = $domain.subst(/^ '.'/, '');
    return unless $host eq $bare || $host.ends-with(".$bare");
    my $expires = 0;
    if %attrs<max-age>:exists {
        $expires = DateTime.now.posix.Int + (%attrs<max-age>.Int max -1);
    } elsif %attrs<expires>:exists {
        my $parsed = try DateTime::Parse.new(%attrs<expires>.Str);
        $expires = $parsed.posix.Int if $parsed.defined;
    }
    self.set($name, $value, :$domain, :path((%attrs<path> // '/').Str),
        :secure(?%attrs<secure>), :$expires);
}
method apply-string(Str $text) {
    for $text.split(';') -> $part {
        my ($k, $v) = $part.trim.split('=', 2);
        self.set($k, $v) if $v.defined && $k.chars && $k.lc ne any(<path domain expires max-age secure httponly samesite>);
    }
}
method save() {
    $!config.initialize;
    atomic-write(self.path, "# Netscape HTTP Cookie File\n" ~ %!entries.values.sort({ self!key($_) }).map({
        (.<domain>, (.<subdomains> ?? 'TRUE' !! 'FALSE'), .<path>,
         (.<secure> ?? 'TRUE' !! 'FALSE'), .<expires>, .<name>, .<value>).join("\t")
    }).join("\n") ~ "\n");
}
method transaction(&change) {
    $cookie-lock.protect: {
    $!config.initialize;
    my $lock = $!config.home.add('cookie.lock').open(:a);
    $lock.lock;
    LEAVE { $lock.close if $lock.defined }
    self.load;
    change(self);
    self.save;
    }
}
method clear() { %!entries = () }
