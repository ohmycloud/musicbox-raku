#!/usr/bin/env raku
use v6.d;
use JSON::Fast;
use MusicBox::TUI::Layout;
# Render fixtures without a daemon, login, network request, or audio device.
my %status = state => 'playing', mode => 'ordered', position => 68, length => 256, volume => 30,
    song => {id => 9, name => '海边的房间', artist => '夏至', album => '夏至', quality => 'lossless', type => 'flac'},
    lyric => {text => '晚风经过海岸，星光落在窗前'};
my @menu = <排行榜 搜索 热门艺术家 新碟上架 精选歌单 歌单分类 我的歌单 我的云盘 主播电台 每日推荐歌曲 每日推荐歌单 私人FM 本地收藏 当前队列 扫码登录 帮助>.map({ %(name => $_) });
my @charts = <飙升榜 新歌榜 原创榜 热歌榜 网易云古典榜 网易云电音榜 网易云中文说唱榜 荣耀音乐热歌榜 小天才热歌榜 实时分享榜>.map({ %(name => $_) });
my @playlists = <我喜欢的音乐 夜晚的独立摇滚 温柔的华语爵士 通勤路上的好心情 关于夏天的回忆 乐队现场 Piano与远方 午后的轻音乐 为时间做过的注解 周末随想>.map({ %(name => $_, creator => {nickname => 'musicbox'}) });
my @songs = (
    {song_id => 1, song_name => '城市的另一边', artist => '旅行的人', album_name => '夜行记'},
    {song_id => 2, song_name => '关于', artist => '记号士', album_name => '为时间做过的注解'},
    {song_id => 3, song_name => '晚风经过的地方', artist => '林间', album_name => '慢慢走'},
    {song_id => 4, song_name => 'A Quiet Afternoon', artist => 'The Harbor', album_name => 'Somewhere'},
    {song_id => 5, song_name => '雨停之后', artist => '白日梦', album_name => '四季'},
    {song_id => 6, song_name => '一个很长的中文歌名也能整齐地显示在列表中', artist => '另一支乐队', album_name => '长夏'},
    {song_id => 7, song_name => '光落在你肩上', artist => '远山', album_name => '晴'},
    {song_id => 8, song_name => 'Between the Lines', artist => 'Sunday Club', album_name => 'Notes'},
    {song_id => 9, song_name => '海边的房间', artist => '夏至', album_name => '夏至'},
    {song_id => 10, song_name => '回家的路', artist => '旅人', album_name => '归途'}
);
say to-json({
    menu => frame(132,30, :items(@menu)),
    charts => frame(132,30, :kind<charts>, :title<排行榜>, :items(@charts), :index(3)),
    playlists => frame(132,30, :%status, :kind<playlists>, :title<我的歌单>, :items(@playlists)),
    songs => frame(132,30, :%status, :kind<songs>, :title<午后的轻音乐>, :items(@songs), :index(8))
});
