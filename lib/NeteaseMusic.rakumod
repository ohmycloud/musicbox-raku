use v6.d;
use Cro::HTTP::Client;
use JSON::Fast;
use Crypt::Random;
use Compress::Zlib;
use NeteaseMusic::Encrypt;
use NeteaseMusic::Cookies;
use MusicBox::Config;
use MusicBox::Store;
use MusicBox::Error;
use MusicBox::HTTP;
unit class NeteaseMusic;

has MusicBox::Config $.config .= new;
has NeteaseMusic::Cookies $.cookies;
has &.transport;
has $!client;
has Lock $!http-lock .= new;
has Str $.base-url = 'https://music.163.com';
has Str $.eapi-base-url = 'https://interface.music.163.com';
has Real $.playlist-cache-ttl = 60;
has %!playlist-cache;
has Lock $!playlist-lock .= new;
submethod TWEAK() { $!cookies //= NeteaseMusic::Cookies.new(:$!config).load }

sub quality-level($quality --> Str) is export {
    my $q = $quality.Str.trim.lc;
    my %map = '0' => 'exhigh', '1' => 'higher', '2' => 'standard', '3' => 'lossless', '4' => 'hires';
    return %map{$q} if %map{$q}:exists;
    return $q if $q eq any(<standard higher exhigh lossless hires jyeffect sky jymaster>);
    die MusicBox::Error.new(:type<invalid_args>, :message("不支持的音质: $quality"));
}
sub form-encode(%data --> Str) is export {
    sub quote(Str() $v) { $v.encode.list.map({
        (48 <= $_ <= 57 || 65 <= $_ <= 90 || 97 <= $_ <= 122 || $_ == any(45,46,95,126))
            ?? .chr !! $_ == 32 ?? '+' !! .fmt('%%%02X')
    }).join }
    %data.keys.sort.map({ quote($_) ~ '=' ~ quote(%data{$_}) }).join('&')
}
method raw(Str $method, Str $url, %form = {}, :%headers = {} --> Hash) {
    return &!transport($method, $url, %form, %headers) if &!transport.defined;
    $!http-lock.protect: {
        my $host = $url.subst(/^ 'https://' | 'http://' /, '').split('/')[0].split(':')[0];
        my $cookie = $!cookies.load.header($host);
        my @headers = 'Accept' => '*/*', 'Accept-Encoding' => 'identity',
            'Referer' => 'https://music.163.com',
            'User-Agent' => 'Mozilla/5.0 MusicBox-Raku/0.4.2',
            |($cookie.chars && !(%headers<Cookie>:exists) ?? ('Cookie' => $cookie,) !! ()),
            |%headers.pairs;
        $!client //= MusicBox::HTTP.new(:timeout($!config.get('http_timeout')), :proxy($!config.get('proxy')));
        my %options = :@headers;
        if $method eq 'POST' {
            %options<content-type> = 'application/x-www-form-urlencoded';
            %options<body> = %form;
        }
        my $response = await $!client.request($method, $url, |%options);
        my @set = $response.headers.grep({ .name.lc eq 'set-cookie' }).map(*.value);
        $!cookies.transaction(-> $jar { $jar.absorb($_, :$host) for @set }) if @set;
        my $bytes = await $response.body-blob;
        my $encoding = ($response.header('content-encoding') // '').Str.lc;
        if $encoding eq 'gzip' || $encoding eq 'deflate' {
            $bytes = Compress::Zlib::Stream.new(:gzip($encoding eq 'gzip')).inflate($bytes);
        }
        my $json = try from-json($bytes.decode);
        return $json if $json ~~ Associative;
        eapi-response-decrypt($bytes)
    }
}
method request(Str $path, %params = {} --> Hash) {
    my %payload = |%params, csrf_token => $!cookies.load.value('__csrf');
    self.raw('POST', $!base-url ~ $path, encrypted-request(%payload))
}
method eapi(Str $path, %params = {} --> Hash) {
    my $device = self.device-id;
    my %header = osver => '16.2', deviceId => $device, os => 'iphone', appver => '9.0.90',
        versioncode => '140', mobilename => '', buildver => DateTime.now.posix.Int.Str,
        resolution => '1920x1080', __csrf => $!cookies.load.value('__csrf'),
        channel => 'distribution', requestId => "{(DateTime.now.posix * 1000).Int}_{(10000.rand.Int).fmt('%04d')}";
    for <MUSIC_U MUSIC_A NMTID> -> $key { %header{$key} = $_ if ($_ = $!cookies.value($key)).chars }
    %header<MUSIC_A>:delete if %header<MUSIC_U>:exists;
    my $api = $path.starts-with('/api/') ?? $path !! '/api' ~ $path;
    my %payload = |%params, e_r => True, header => %header;
    self.raw('POST', $!eapi-base-url ~ '/eapi/' ~ $api.substr(5), eapi-encrypt($api, %payload),
        :headers({ Cookie => %header.pairs.map({ "{.key}={.value}" }).join('; '),
            'User-Agent' => 'NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)' }))
}
method device-id() {
    $!cookies.transaction(-> $jar {
        unless $jar.value('deviceId').chars { $jar.set('deviceId', hex(crypt_random_buf(26)).uc) }
    }) unless $!cookies.load.value('deviceId').chars;
    $!cookies.value('deviceId')
}
method anonymous-context() {
    my $device = self.device-id;
    $!cookies.transaction(-> $jar {
        my %defaults = deviceId => $device, os => 'pc', appver => '3.1.17.204416',
            osver => 'Microsoft-Windows-10-Professional-build-19045-64bit', channel => 'netease',
            __remember_me => 'true', _ntes_nuid => hex(crypt_random_buf(32)),
            WNMCID => "raku01.{(DateTime.now.posix * 1000).Int}.01.0", WEVNSM => '1.0.0';
        for %defaults.kv -> $k, $v { $jar.set($k, $v) unless $jar.value($k).chars }
        $jar.set('_ntes_nnid', "{$jar.value('_ntes_nuid')},{(DateTime.now.posix * 1000).Int}")
            unless $jar.value('_ntes_nnid').chars;
    });
}
method register-anonymous() {
    self.anonymous-context;
    self.request('/weapi/register/anonimous', { username => anonymous-username(self.device-id) })
}
method login-key() {
    self.anonymous-context;
    my %r = self.request('/weapi/login/qrcode/unikey', { type => 3 });
    %r<unikey> // %r<data><unikey> // ''
}
method login-url(Str $key) { "https://music.163.com/login?codekey=$key" }
method login-check(Str $key) {
    self.anonymous-context;
    my %r = self.request('/weapi/login/qrcode/client/login', { type => 3, key => $key });
    if (%r<code> // 0) == 803 {
        self.clear-playlist-cache;
        $!cookies.transaction(-> $jar { $jar.apply-string(%r<cookie> // '') });
        my %info = self.account;
        MusicBox::Store.new(:$!config).update(-> %d {
            %d<user> = { user_id => %info<account><id> // '', nickname => %info<profile><nickname> // '',
                username => %info<profile><nickname> // '', password => '' };
        });
    }
    %r
}
method account() {
    my %r = self.request('/weapi/nuser/account/get');
    (%r<account> || %r<profile>) ?? %r !! self.request('/weapi/w/nuser/account/get')
}
method logout() {
    self.clear-playlist-cache;
    self.eapi('/api/logout');
    $!cookies.transaction(-> $jar { $jar.clear });
    MusicBox::Store.new(:$!config).update(-> %d { %d<user> = empty-state()<user> });
}
method require-login() {
    my %r = self.account;
    die MusicBox::Error.new(:type<not_logged_in>, :message('未登录或登录已过期'),
        :hint('musicbox auth login --no-wait --json')) unless %r<account> || %r<profile>;
    %r
}
method search(Str $keyword, Str :$type = 'song', Int :$limit = 20, Int :$offset = 0) {
    my %types = song => 1, artist => 100, album => 10, playlist => 1000, dj => 1009;
    die MusicBox::Error.new(:type<invalid_args>, :message("未知搜索类型: $type")) unless %types{$type}:exists;
    self.request('/weapi/search/get', { s => $keyword, type => %types{$type}, :$limit, :$offset, total => 'true' })<result> // {}
}
method details(@ids) {
    my @songs;
    for @ids.rotor(500, :partial) -> @batch {
        @songs.append((self.request('/weapi/v3/song/detail', {
            c => wire-json(@batch.map({ %( id => .Int ) }).Array), ids => wire-json(@batch.Array) })<songs> // []).List);
    }
    @songs.Array
}
method urls(@ids, :$quality = $!config.get('music_quality')) {
    my $level = quality-level($quality);
    my @urls;
    for @ids.rotor(350, :partial) -> @batch {
        my @data = (self.eapi('/api/song/enhance/player/url/v1', { ids => wire-json(@batch.map(*.Int).Array),
            :$level, encodeType => $level eq any(<lossless hires jymaster>) ?? 'flac' !! 'mp3' })<data> // []).List;
        unless @data {
            my %rates = standard => 128000, higher => 192000, exhigh => 320000;
            @data = (self.request('/weapi/song/enhance/player/url', { ids => @batch.Array,
                br => %rates{$level} // 999000 })<data> // []).List;
        }
        @urls.append(@data);
    }
    @urls.Array
}
method songs(@input, :$quality = $!config.get('music_quality'), Bool :$details = True,
        Bool :$resolve-urls = True) {
    return [] unless @input;
    my @ids = @input.map({ $_ ~~ Associative ?? ($_<id> // $_<song_id>).Int !! .Int });
    my %details = ($details ?? self.details(@ids) !! @input).map({ .<id>.Str => $_ });
    my %urls = $resolve-urls ?? self.urls(@ids, :$quality).map({ .<id>.Str => $_ }) !! ();
    @ids.map(-> $id {
        my %song = %details{$id.Str} // @input.first({ $_ ~~ Associative && ($_<id> // 0) == $id }) // { :$id };
        normalize-song(%song, %urls{$id.Str} // {})
    }).Array
}
sub normalize-song(%s, %url = {} --> Hash) is export {
    my %album = %s<al> // %s<album> // {};
    my @artists = (%s<ar> // %s<artists> // []).List;
    { song_id => %s<id>, song_name => %s<name> // '', artist => @artists.map(*.<name>).join(', '),
      album_name => %album<name> // '未知专辑', album_id => %album<id> // '',
      duration => ((%s<dt> // %s<duration> // 0) / 1000).Int,
      mp3_url => %url<url> // '', quality => %url<level> // '', type => %url<type> // '',
      level => %url<level> // '', expires => %url<expi> // -1, get_time => DateTime.now.posix.Int,
      free_trial => so %url<freeTrialInfo>, media_duration => ((%url<time> // 0) / 1000).Int }
}
method playlist(Int $id) {
    my %params = :$id, n => 100000, s => 8;
    my %r;
    try {
        %r = self.eapi('/api/v6/playlist/detail', %params);
        CATCH {
            default {
                .rethrow unless dns-failure($_);
                # This read is also served by the web origin when interface DNS fails.
                %r = self.request('/weapi/v6/playlist/detail', %params);
            }
        }
    }
    die MusicBox::Error.new(:message('无法读取歌单，请稍后重试')) unless (%r<code> // 200) == 200;
    %r<playlist><trackIds> // []
}
method clear-playlist-cache() { $!playlist-lock.protect({ %!playlist-cache = () }) }
method playlist-songs(Int $id, Bool :$refresh = False, Bool :$resolve-urls = True) {
    $!playlist-lock.protect: {
        my $key = "$id:" ~ ($resolve-urls ?? quality-level($!config.get('music_quality')) !! 'metadata');
        if !$refresh && (%!playlist-cache{$key}:exists) && %!playlist-cache{$key}<until> > now {
            return %!playlist-cache{$key}<items>.map({ .clone }).Array;
        }
        my @songs = self.songs(self.playlist($id), :$resolve-urls).List;
        if %!playlist-cache.elems >= 5 {
            %!playlist-cache{%!playlist-cache.keys.sort({ %!playlist-cache{$_}<until> })[0]}:delete;
        }
        %!playlist-cache{$key} = { until => now + $!playlist-cache-ttl, items => @songs.Array };
        @songs.map({ .clone }).Array
    }
}
method toplists() { self.raw('GET', "$!base-url/api/toplist")<list> // [] }
method artists(Int $id) { self.request("/weapi/v1/artist/$id")<hotSongs> // [] }
method top-artists(Int :$limit = 100, Int :$offset = 0) {
    self.request('/weapi/artist/top', { :$limit, :$offset, total => True })<artists> // []
}
method album(Int $id) { self.request("/weapi/v1/album/$id")<songs> // [] }
method new-albums(Int :$limit = 50) { self.request('/weapi/album/new', { area => 'ALL', :$limit, offset => 0, total => True })<albums> // [] }
method artist-albums(Int $id) { self.request("/weapi/artist/albums/$id", { limit => 50, offset => 0, total => True })<hotAlbums> // [] }
method playlists(Str :$category = '全部', Str :$order = 'hot', Int :$limit = 50) {
    self.request('/weapi/playlist/list', { cat => $category, :$order, :$limit, offset => 0, total => 'true' })<playlists> // []
}
method playlist-categories() { self.request('/weapi/playlist/catalogue') }
method user-playlists(Int $uid) { self.request('/weapi/user/playlist', { :$uid, limit => 100, offset => 0 })<playlist> // [] }
method cloud() {
    my @all;
    loop (my $offset = 0; ; $offset += 100) {
        my %r = self.request('/weapi/v1/cloud/get', { limit => 100, :$offset });
        @all.append((%r<data> // []).map({ $_<simpleSong> // $_<song> // $_ }));
        last unless %r<hasMore> && (%r<data> // []).elems;
    }
    @all.Array
}
method recommend(Str $target = 'songs', Int :$limit = 20) {
    if $target eq 'playlists' { return self.request('/weapi/v1/discovery/recommend/resource')<recommend> // [] }
    my %r = self.request('/weapi/v3/discovery/recommend/songs', { afresh => False });
    (%r<recommend> // %r<data><dailySongs> // []).head($limit).Array
}
method fm() { self.request('/weapi/v1/radio/get')<data> // [] }
method fm-trash(Int $id) { self.request('/weapi/radio/trash/add', { songId => $id, alg => 'RT', time => 25 }) }
method comments(Int $id, Int :$limit = 20, Int :$offset = 0) {
    self.request("/weapi/v1/resource/comments/R_SO_4_$id/", { rid => $id, :$limit, :$offset, total => 'false' })
}
method like(Int $id, Bool :$like = True) {
    my %info = self.require-login;
    self.eapi('/api/song/like', { trackId => $id, userid => %info<account><id>, :$like })
}
method lyrics(Int $id) {
    self.eapi('/api/song/lyric/v1', { :$id, cp => False, tv => 0, lv => 0, rv => 0, kv => 0, yv => 0, ytv => 0, yrv => 0 })
}
method radios() { self.request('/weapi/djradio/hot/v1', { limit => 50, offset => 0 })<djRadios> // [] }
method programs(Int $id) {
    my @songs;
    my %seen;
    loop (my $offset = 0; ; $offset += 500) {
        my %r = self.request('/weapi/dj/program/byradio', { radioId => $id, limit => 500, :$offset, asc => False });
        my @page = (%r<programs> // []).List;
        my @fresh = @page.grep({ .<mainSong><id>.defined && !%seen{.<mainSong><id>.Str}++ });
        @songs.append(@fresh.map(*.<mainSong>));
        last if !@fresh || ((%r<more>:exists) && !%r<more>);
    }
    @songs.Array
}
method download(Str $url, IO::Path $path) {
    die MusicBox::Error.new(:message('下载文件已存在')) if $path.e;
    my $response = await MusicBox::HTTP.new(:timeout(120), :proxy($!config.get('proxy'))).request('GET', $url);
    my $part = $path.parent.add($path.basename ~ ".{$*PID}.{hex(crypt_random_buf(6))}.part");
    my $file = $part.open(:w, :bin, :createonly);
    LEAVE { if $file.defined { try $file.close; $part.unlink if $part.defined && $part.e } }
    react whenever $response.body-byte-stream -> $bytes { $file.write($bytes) }
    $file.close;
    die MusicBox::Error.new(:message('下载文件已存在')) if $path.e;
    $part.rename($path);
}
