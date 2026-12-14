import Foundation

/// QQ Music (tx) source. The open, unsigned endpoints used here are the same
/// ones paopao-refactor's MusicApi.ts calls for search / charts / lyrics / vkey.
final class QQMusicSource: MusicSource {
    let id = "tx"
    let name = "QQ音乐"
    let alias = "QQ音乐"

    private let session = URLSession.shared
    private let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    private let referer = "https://y.qq.com/"

    private func getJSON(_ urlString: String, cookie: String = "") async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            NSLog("[QQ] bad url: %@", urlString)
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        // No `Origin` header: these endpoints are not CORS requests, and QQ
        // rejects any request carrying one with HTTP 400 + an empty body,
        // which looked like "search returns no results".
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return json
        }
        // Search endpoints sometimes return callback({...})
        if let text = String(data: data, encoding: .utf8),
           let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
           let sub = String(text[start...end]).data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: sub) as? [String: Any] {
            return json
        }
        NSLog("[QQ] unparseable response status=%d len=%d head=%@",
              status, data.count,
              String(data: data.prefix(120), encoding: .utf8) ?? "<binary>")
        throw URLError(.cannotParseResponse)
    }

    // MARK: - Search

    func search(keyword: String, page: Int = 1) async throws -> [Song] {
        // `.urlQueryAllowed` leaves `&` and `+` unescaped, which corrupts the
        // query for keywords containing them (and mangles some CJK input).
        // Percent-encode everything outside the unreserved set instead.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let q = keyword.addingPercentEncoding(withAllowedCharacters: allowed) ?? keyword
        let url = "https://c.y.qq.com/soso/fcgi-bin/search_cp?p=\(page)&n=30&w=\(q)&agid=1&lossless=0"
        let json = try await getJSON(url)
        guard let data = json["data"] as? [String: Any],
              let song = data["song"] as? [String: Any],
              let list = song["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { parseSong($0) }
    }

    // MARK: - Charts

    func chart(topID: Int, page: Int = 1) async throws -> [Song] {
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg?topid=\(topID)&format=json&page=\(page)&type=top&tpl=mac"
        let json = try await getJSON(url)
        guard let list = json["songlist"] as? [[String: Any]] else { return [] }
        return list.compactMap { entry -> Song? in
            guard let data = entry["data"] as? [String: Any] else { return nil }
            return parseSong(data)
        }
    }

    // MARK: - Playlists (QQ official, guest-accessible)

    /// 分类推荐歌单（fcg_get_diss_by_tag.fcg，与 RN getRecommendPlaylists 一致）。
    func recommendPlaylists(categoryId: String = "10000000", limit: Int = 30, sortId: Int = 5) async throws -> [Playlist] {
        let url = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg?rnd=\(Double.random(in: 0..<1))&g_tk=5381&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0&categoryId=\(categoryId)&sortId=\(sortId)&sin=0&ein=\(limit - 1)"
        let json = try await getJSON(url)
        guard let data = json["data"] as? [String: Any],
              let list = data["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = str(item["dissid"]), !id.isEmpty,
                  let title = str(item["dissname"]) else { return nil }
            let listen = double(item["listennum"])
            return Playlist(
                id: id,
                title: clean(title),
                subtitle: "",
                cover: (str(item["imgurl"]) ?? "").replacingOccurrences(of: "http://", with: "https://"),
                playCount: formatCount(listen)
            )
        }
    }

    /// 歌单详情（歌曲列表）。空歌单 / 读不到时返回空列表，不再用「歌单标题」
    /// 搜索兜底——那会把搜索结果伪装成歌单里的歌，出现「本来是空的，点进来却有歌」。
    func playlistDetail(dissid: String, fallbackTitle: String = "") async -> [Song] {
        await playlistDetail(dissid: dissid, cookie: "", uin: "")
    }

    /// 带登录态的歌单详情（读「我喜欢」等私有歌单需要 cookie + g_tk）。
    func playlistDetail(dissid: String, cookie: String, uin: String) async -> [Song] {
        guard !dissid.isEmpty else { return [] }
        let gtk = cookie.isEmpty ? 5381 : Self.computeGtk(from: cookie)
        let numUin = Int(uin.replacingOccurrences(of: "^[a-zA-Z]+", with: "",
                                                  options: .regularExpression)) ?? 0
        let url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&disstid=\(dissid)&format=json&g_tk=\(gtk)&loginUin=\(numUin)&hostUin=0&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        if let json = try? await getJSON(url, cookie: cookie),
           let cdlist = json["cdlist"] as? [[String: Any]],
           let songs = cdlist.first?["songlist"] as? [[String: Any]] {
            return songs.compactMap { parseSong($0) }
        }
        return []
    }

    // MARK: - Cloud playlists: add / remove songs

    /// Add/remove a song to the logged-in account's 「我喜欢」 playlist.
    /// Uses the fixed "我喜欢" dirids (201/205) since `likesDirid` from the
    /// profile page is a taoge dissid, not a dirid.
    @discardableResult
    func setCloudLike(_ song: Song, liked: Bool, cookie: String, uin: String) async -> Bool {
        for dirid in ["201", "205"] {
            if await addSongToCloud(song, dirid: dirid, dissid: "", add: liked,
                                    cookie: cookie, uin: uin) { return true }
        }
        return false
    }

    /// Add a song to an arbitrary user-created cloud playlist.
    /// `dirid` is the write-side id; `dissid` (read-side) enables an extra
    /// qzone fallback when the splcloud endpoints don't accept the dirid.
    @discardableResult
    func addSong(toPlaylistDirid dirid: String, dissid: String,
                 song: Song, cookie: String, uin: String) async -> Bool {
        await addSongToCloud(song, dirid: dirid, dissid: dissid, add: true,
                             cookie: cookie, uin: uin)
    }

    /// Write a song to / from a cloud playlist via plain form-encoded WebFcg
    /// endpoints (same protocol as profile/search — no AG-1 signing needed),
    /// mirroring the RN `addSongsToPlaylist` / `removeSongsFromPlaylist` chain.
    @discardableResult
    private func addSongToCloud(_ song: Song, dirid: String, dissid: String, add: Bool,
                                cookie: String, uin: String) async -> Bool {
        let mid = song.songmid.isEmpty ? song.songid : song.songmid
        guard !mid.isEmpty, !dirid.isEmpty, !cookie.isEmpty, !uin.isEmpty else { return false }
        let numUin = Int(uin.replacingOccurrences(of: "^[a-zA-Z]+", with: "",
                                                  options: .regularExpression)) ?? 0

        // 优先走 AG-1 的 PlaylistDetailWrite —— 实测唯一真正生效的通道。
        // 添加(AddSonglist)和删除(DelSonglist)都必须走它：之前删除被 `if add` 挡在
        // 门外只能走 WebFcg 兜底（实测不生效），导致「取消收藏不生效」。
        if let dir = Int(dirid), dir > 0 {
            var songId = Int(song.songid)
            if (songId ?? 0) <= 0 {
                songId = await getSongIdByMid(mid)
                #if DEBUG
                if (songId ?? 0) <= 0 {
                    NSLog("[QQ-Write] songid 换取失败 mid=%@ —— AG-1 通道不可用，只能走 WebFcg 兜底", mid)
                }
                #endif
            }
            if let sid = songId, sid > 0,
               await playlistDetailWrite(add: add, dirid: dir, songId: sid,
                                         cookie: cookie, uin: uin) {
                return true
            }
        }

        // Each entry: (path, form body). Tried in order until one succeeds.
        var attempts: [(String, String)] = []
        if add {
            attempts = [
                ("/splcloud/fcgi-bin/fcg_music_add2songlist.fcg",
                 "dirid=\(dirid)&midlist=\(mid)&songtype=13&adtag=0&onlysong=0&platform=yqq&cid=205361747"),
                ("/splcloud/fcgi-bin/fcg_music_add_fav_song2.fcg",
                 "dirid=\(dirid)&midlist=\(mid)&songtype=13&adtag=0&onlysong=0&platform=yqq"),
                ("/splcloud/fcgi-bin/fcg_set_fav_songlist_new.fcg",
                 "dirid=\(dirid)&disstid=\(dissid)&idlist=\(mid)&songidlist=&touin=\(numUin)")
            ]
            if !dissid.isEmpty {
                attempts.append(("/qzone/fcg-bin/fcg_ucc_set_songlist_cp.fcg",
                                 "disstid=\(dissid)&songmidlist=\(mid)&songidlist=&touin=\(numUin)&op=add&platform=yqq.json"))
            }
        } else {
            attempts = [
                ("/splcloud/fcgi-bin/fcg_music_del_song_from_songlist.fcg",
                 "dirid=\(dirid)&midlist=\(mid)&songidlist=&adtag=0&onlysong=0&platform=yqq&cid=205361747"),
                ("/splcloud/fcgi-bin/fcg_del_diss_song.fcg",
                 "dirid=\(dirid)&songmidlist=\(mid)&songidlist=&platform=yqq")
            ]
            if !dissid.isEmpty {
                attempts.append(("/qzone/fcg-bin/fcg_ucc_deldisssong_cp.fcg",
                                 "disstid=\(dissid)&songmidlist=\(mid)&songidlist=&touin=\(numUin)&platform=yqq.json"))
            }
        }

        for (path, body) in attempts {
            if await webFcgWrite(path: path, body: body, cookie: cookie, uin: uin) {
                return true
            }
        }
        return false
    }

    /// POST one plain form-encoded WebFcg write and report whether QQ accepted it.
    private func webFcgWrite(path: String, body: String, cookie: String, uin: String) async -> Bool {
        let gtk = Self.computeGtk(from: cookie)
        #if DEBUG
        // g_tk == 5381 说明 cookie 里没取到 p_skey/skey/qm_keyst —— 写接口会
        // 因此被判未登录而拒绝，这是「收藏/加歌单没同步到账号」最可能的根因。
        NSLog("[QQ-Write] webFcg %@ gtk=%d %@ uin=%@", path, gtk,
              gtk == 5381 ? "(未取到鉴权token!)" : "", uin)
        #endif
        let numUin = Int(uin.replacingOccurrences(of: "^[a-zA-Z]+", with: "",
                                                  options: .regularExpression)) ?? 0
        var comps = URLComponents(string: "https://c.y.qq.com\(path)")!
        comps.queryItems = [
            URLQueryItem(name: "g_tk", value: String(gtk)),
            URLQueryItem(name: "loginUin", value: String(numUin)),
            URLQueryItem(name: "hostUin", value: "0"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "inCharset", value: "utf8"),
            URLQueryItem(name: "outCharset", value: "utf-8"),
            URLQueryItem(name: "notice", value: "0"),
            URLQueryItem(name: "platform", value: "yqq.json"),
            URLQueryItem(name: "needNewCode", value: "0")
        ]
        guard let url = comps.url else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Percent-encode values only; keep `&` / `=` as form separators.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = body.split(separator: "&").compactMap { pair -> String? in
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { return nil }
            let k = kv[0].addingPercentEncoding(withAllowedCharacters: allowed) ?? kv[0]
            let v = kv[1].addingPercentEncoding(withAllowedCharacters: allowed) ?? kv[1]
            return "\(k)=\(v)"
        }.joined(separator: "&")
        req.httpBody = encoded.data(using: .utf8)
        guard let (data, _) = try? await session.data(for: req),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        let code = (json["code"] as? NSNumber)?.intValue
            ?? (json["retcode"] as? NSNumber)?.intValue ?? -1
        let subcode = (json["subcode"] as? NSNumber)?.intValue ?? -1
        return code == 0 && subcode <= 0
    }

    /// 用 songmid 换数字 songid（写操作必需）。music.pf_song_detail_svr 免登录可用。
    private func getSongIdByMid(_ mid: String) async -> Int? {
        guard !mid.isEmpty else { return nil }
        let body: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "request": [
                "module": "music.pf_song_detail_svr",
                "method": "get_song_detail",
                "param": ["song_mid": mid]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let jsonStr = String(data: data, encoding: .utf8),
              let encoded = jsonStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=\(encoded)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        guard let (respData, _) = try? await session.data(for: req),
              let json = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any],
              let request = json["request"] as? [String: Any],
              let dataObj = request["data"] as? [String: Any],
              let track = dataObj["track_info"] as? [String: Any] else { return nil }
        let id = Int(double(track["id"]))
        return id > 0 ? id : nil
    }

    /// 通过 zzc 签名 + ag-1 加密调用 music.musicasset.PlaylistDetailWrite/AddSonglist。
    /// 这是 RN 实测 code=0 且云端确实 +1 的写入通道。
    private func playlistDetailWrite(add: Bool, dirid: Int, songId: Int,
                                     cookie: String, uin: String) async -> Bool {
        let numUin = Int(uin.replacingOccurrences(of: "^[a-zA-Z]+", with: "",
                                                  options: .regularExpression)) ?? 0
        let gtk = Self.computeGtk(from: cookie)
        #if DEBUG
        NSLog("[QQ-Write] playlistDetailWrite add=%d dirid=%d songId=%d gtk=%d %@",
              add ? 1 : 0, dirid, songId, gtk, gtk == 5381 ? "(未取到鉴权token!)" : "")
        #endif
        let reqBody: [String: Any] = [
            "comm": [
                "cv": 4747474, "ct": 24, "format": "json",
                "inCharset": "utf-8", "outCharset": "utf-8", "notice": 0,
                "platform": "yqq.json", "needNewCode": 1,
                "uin": numUin, "g_tk": gtk, "g_tk_new_20200303": gtk
            ],
            "req_1": [
                "module": "music.musicasset.PlaylistDetailWrite",
                "method": add ? "AddSonglist" : "DelSonglist",
                "param": [
                    "dirId": dirid,
                    "v_songInfo": [["songId": songId, "songType": 0]]
                ]
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: reqBody),
              let bodyStr = String(data: bodyData, encoding: .utf8) else { return false }
        let sign = AG1Signer.sign(bodyStr)
        let encrypted = AG1Signer.encodeRequest(bodyStr)
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "https://u6.y.qq.com/cgi-bin/musics.fcg?_=\(ts)&encoding=ag-1&sign=\(sign)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("\"Google Chrome\";v=\"149\", \"Chromium\";v=\"149\", \"Not)A;Brand\";v=\"24\"", forHTTPHeaderField: "sec-ch-ua")
        req.setValue("?0", forHTTPHeaderField: "sec-ch-ua-mobile")
        req.setValue("\"Windows\"", forHTTPHeaderField: "sec-ch-ua-platform")
        req.setValue("empty", forHTTPHeaderField: "sec-fetch-dest")
        req.setValue("cors", forHTTPHeaderField: "sec-fetch-mode")
        req.setValue("same-site", forHTTPHeaderField: "sec-fetch-site")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        // 关键：u6.y.qq.com 的 ag-1 接口要求 body 是 base64 文本，不是原始二进制。
        // RN 的 @jixun/qmweb-sign.encodeAG1Request 返回的就是 base64 字符串；这里
        // 之前直接发 Data 导致服务端回 code=2001（写操作全部静默失败）。
        req.httpBody = Data(encrypted.base64EncodedString().utf8)
        guard let (data, _) = try? await session.data(for: req) else { return false }
        // 响应通常是 ag-1 XOR 加密的 JSON；个别接口/状态下会直接返回明文。
        // 两种都试，避免「其实删成功了但解不出响应 → 误报失败」。
        var json: [String: Any]?
        if let jsonStr = AG1Signer.decodeResponse(data),
           let parsed = (try? JSONSerialization.jsonObject(with: Data(jsonStr.utf8))) as? [String: Any] {
            json = parsed
        } else if let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            json = parsed
        }
        guard let json else { return false }
        let r1 = json["req_1"] as? [String: Any]
        let code = (r1?["code"] as? NSNumber)?.intValue ?? (json["code"] as? NSNumber)?.intValue ?? -1
        return code == 0
    }

    // MARK: - Singers (musicu.fcg, guest-accessible)

    /// 歌手列表（music.musichallSinger.SingerList，与 RN getSingerList 模块名一致）。
    /// area: -100 热门 / 3 华语 / 16 韩国 / 8 日本 / 5 欧美（QQ 地区码）。
    func singerList(area: Int, limit: Int = 40) async throws -> [Singer] {
        let payload: [String: Any] = [
            "req": [
                "module": "music.musichallSinger.SingerList",
                "method": "GetSingerList",
                "param": ["area": area, "sex": -100, "genre": -100, "index": -100, "sin": 0, "cur_page": 1]
            ]
        ]
        let json = try await musicu(payload)
        guard let req = json["req"] as? [String: Any],
              req["code"] as? Int == 0,
              let data = req["data"] as? [String: Any] else { return [] }
        // 热门榜用 hotlist，地区榜用 singerlist（与 RN 一致）
        let raw = (area == -100 ? data["hotlist"] : data["singerlist"]) as? [[String: Any]] ?? []
        return raw.prefix(limit).compactMap { item in
            let mid = str(item["singer_mid"]) ?? str(item["singerMID"]) ?? str(item["mid"]) ?? ""
            let name = str(item["singer_name"]) ?? str(item["singerName"]) ?? str(item["name"]) ?? ""
            guard !mid.isEmpty, !name.isEmpty else { return nil }
            let pic = str(item["singerPic"]) ?? str(item["singer_pic"]) ?? ""
            let cover = pic.isEmpty
                ? "https://y.gtimg.cn/music/photo_new/T001R500x500M000\(mid).jpg"
                : pic
            return Singer(id: mid, name: clean(name), cover: cover,
                          songNum: Int(double(item["songNum"])))
        }
    }

    // MARK: - Albums (musicu.fcg, guest-accessible)

    /// 专辑畅销榜（music.musicMall.MallAlbumBestSellerSvr，与 RN getAlbumBestSellerRank 一致）。
    /// rankType: day / week / year / all。
    func albumBestSellerRank(rankType: String, limit: Int = 20) async throws -> [Album] {
        let payload: [String: Any] = [
            "req_1": [
                "module": "music.musicMall.MallAlbumBestSellerSvr",
                "method": "GetBestSellerRank",
                "param": ["RankType": rankType, "AlbumType": "all"]
            ]
        ]
        let json = try await musicu(payload)
        guard let req = json["req_1"] as? [String: Any],
              req["code"] as? Int == 0,
              let data = req["data"] as? [String: Any],
              let rank = data["Rank"] as? [[String: Any]] else { return [] }
        return rank.prefix(limit).compactMap { entry in
            guard let info = entry["AlbumInfo"] as? [String: Any],
                  let mid = str(info["Mid"]), !mid.isEmpty,
                  let name = str(info["Name"]) else { return nil }
            let singers = str(info["SingersName"])
                ?? (info["Singers"] as? [[String: Any]])?
                    .compactMap { str($0["Name"]) }.joined(separator: " / ")
                ?? ""
            // 销量挂在榜单项上（不是 AlbumInfo），价格与发行时间在 AlbumInfo 里。
            return Album(
                id: mid,
                title: clean(name),
                artist: clean(singers),
                cover: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(mid).jpg",
                releaseTime: double(info["PublicTime"]),
                sales: Int(double(entry["SalesVolume"])),
                price: Int(double(info["Price"]))
            )
        }
    }

    /// 专辑详情（歌曲列表）。模块名必须带 musichall 前缀（游客态可读）。
    func albumDetail(albumMid: String) async -> [Song] {
        let payload: [String: Any] = [
            "req_1": [
                "module": "music.musichallAlbum.AlbumSongList",
                "method": "GetAlbumSongList",
                "param": ["albumMid": albumMid]
            ]
        ]
        guard let json = try? await musicu(payload),
              let req = json["req_1"] as? [String: Any],
              req["code"] as? Int == 0,
              let data = req["data"] as? [String: Any],
              let songList = data["songList"] as? [[String: Any]] else { return [] }
        return songList.compactMap { entry in
            guard let song = entry["songInfo"] as? [String: Any] else { return nil }
            let mid = str(song["mid"]) ?? ""
            let name = str(song["name"]) ?? str(song["title"]) ?? ""
            if mid.isEmpty || name.isEmpty { return nil }
            let singers = (song["singer"] as? [[String: Any]])?
                .compactMap { str($0["name"]) }.joined(separator: "、") ?? ""
            let albumName = (song["album"] as? [String: Any]).flatMap { str($0["name"]) } ?? ""
            let am = (song["album"] as? [String: Any]).flatMap { str($0["mid"]) } ?? albumMid
            return Song(
                id: "tx_\(mid)", source: "tx", songmid: mid, songid: "",
                title: clean(name), artist: clean(singers), album: clean(albumName),
                cover: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(am).jpg",
                coverHD: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(am).jpg",
                interval: Int(double(song["interval"]))
            )
        }
    }

    // MARK: - User library (requires login cookie, legacy endpoint works)

    struct UserPlaylist: Identifiable {
        let id: String        // dissid（读详情用）
        var dirid: Int        // dirid（写操作用，读详情别用这个）
        var title: String
        var cover: String
        var subtitle: String
    }

    struct UserProfile {
        var nickname: String
        var playlists: [UserPlaylist]
        var likesDirid: String     // 「我喜欢」的 taoge id（jumpurl 里解析）
        var likesCover: String
    }

    /// 登录用户主页：我的歌单列表 + 「我喜欢」入口（fcg_get_profile_homepage.fcg，
    /// 老接口带 cookie + g_tk 实测可用——ag-1 Feed 的 zzc 签名校验暂绕不过）。
    func fetchUserProfile(cookie: String, uin: String) async -> UserProfile? {
        guard !cookie.isEmpty, !uin.isEmpty else { return nil }
        // g_tk 由 qm_keyst 计算（与 RN computeGtk 一致）
        var hash: UInt32 = 5381
        var skey = ""
        if let r = cookie.range(of: "qm_keyst=([^;]+)", options: .regularExpression) {
            skey = String(cookie[r]).replacingOccurrences(of: "qm_keyst=", with: "")
        }
        for ch in skey.unicodeScalars { hash = hash &* 33 &+ ch.value }
        let gtk = hash & 0x7FFFFFFF
        let url = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cv=4747474&ct=20&format=json&inCharset=utf-8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=1&uin=\(uin)&g_tk_new_20200303=\(gtk)&g_tk=\(gtk)&cid=205360838&userid=0&reqfrom=1&reqtype=0"
        guard let urlObj = URL(string: url) else { return nil }
        var req = URLRequest(url: urlObj)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["code"] as? Int == 0,
              let d = json["data"] as? [String: Any] else { return nil }

        let nickname = (d["creator"] as? [String: Any]).flatMap { str($0["nick"]) } ?? ""
        var playlists: [UserPlaylist] = []
        if let mydiss = d["mydiss"] as? [String: Any],
           let list = mydiss["list"] as? [[String: Any]] {
            for item in list {
                guard let id = str(item["dissid"]) else { continue }
                let dirid = Int(double(item["dirid"]))
                #if DEBUG
                if dirid <= 0 {
                    // dirid=0 的歌单会被「添加到歌单」选择器过滤掉（不可写），
                    // 打出来便于确认为什么某些歌单点不到。
                    NSLog("[QQ-Profile] 歌单 dirid=0 不可写 id=%@ title=%@",
                          id, str(item["title"]) ?? "")
                }
                #endif
                playlists.append(UserPlaylist(
                    id: id,
                    dirid: dirid,
                    title: str(item["title"]) ?? "",
                    cover: (str(item["picurl"]) ?? "").replacingOccurrences(of: "http://", with: "https://"),
                    subtitle: str(item["subtitle"]) ?? ""
                ))
            }
        }
        // 「我喜欢」藏在 mymusic[0].jumpurl（taoge.html?id=xxx）
        var likesId = ""
        var likesCover = ""
        if let mymusic = d["mymusic"] as? [[String: Any]], let first = mymusic.first {
            likesCover = (str(first["picurl"]) ?? "").replacingOccurrences(of: "http://", with: "https://")
            if let jump = str(first["jumpurl"]),
               let range = jump.range(of: "id=(\\d+)", options: .regularExpression) {
                likesId = String(jump[range]).replacingOccurrences(of: "id=", with: "")
            }
        }
        return UserProfile(nickname: nickname, playlists: playlists,
                           likesDirid: likesId, likesCover: likesCover)
    }

    // MARK: - Personalized recommend feed (requires login cookie)

    /// 登录用户的个性化推荐（music.recommend.RecommendFeed，与 RN getRecommendFeedAllSongs 一致）。
    /// 从全部模块提取 type=200 的单曲卡并去重。游客态返回空（无可播单曲卡），
    /// 调用方应回退到榜单逻辑。
    func recommendFeedSongs(cookie: String, uin: String, page: Int = 1) async -> [Song] {
        guard !cookie.isEmpty, !uin.isEmpty else { return [] }
        let payload: [String: Any] = [
            "req_1": [
                "module": "music.recommend.RecommendFeed",
                "method": "get_recommend_feed",
                "param": ["direction": 0, "page": page, "v_cache": [], "v_uniq": [], "s_num": 0]
            ]
        ]
        let json = (try? await musicu(payload, cookie: cookie, uin: uin)) ?? [:]
        let req = json["req_1"] as? [String: Any]
        NSLog("[BM-Feed] req_1 code=%@", req?["code"] as? Int ?? -999)
        guard let req, req["code"] as? Int == 0,
              let data = req["data"] as? [String: Any],
              let shelves = data["v_shelf"] as? [[String: Any]] else {
            NSLog("[BM-Feed] no shelves, json keys=%@", Array(json.keys).joined(separator: ","))
            return []
        }
        NSLog("[BM-Feed] shelves=%d", shelves.count)

        var songs: [Song] = []
        var seen = Set<String>()
        for shelf in shelves {
            let niches = shelf["v_niche"] as? [[String: Any]] ?? []
            for niche in niches {
                let cards = niche["v_card"] as? [[String: Any]] ?? []
                for card in cards where (card["type"] as? Int) == 200 {
                    guard let id = str(card["id"]), !id.isEmpty, !seen.contains(id) else { continue }
                    seen.insert(id)
                    let title = str(card["title"]) ?? ""
                    if title.isEmpty { continue }
                    // Feed 卡片只给数字推荐 id，没有真 songmid —— 播放链路会
                    // 用标题+歌手搜索真实 mid（与 RN resolve.ts 的兜底一致）。
                    let artist = str(card["subtitle"]) ?? ""
                    let cover = str(card["cover"]) ?? ""
                    _ = cleanTemplate((shelf["title_content"] as? [String: Any]).flatMap { str($0["title"]) }
                        ?? str(shelf["title_template"]) ?? "")
                    songs.append(Song(
                        id: "tx_\(id)", source: "tx",
                        songmid: "", songid: id,
                        title: clean(title), artist: clean(artist),
                        album: "", cover: cover, coverHD: cover,
                        interval: 0, quality: nil
                    ))
                }
            }
        }
        return songs
    }

    /// 清洗模板占位符（如「听「{String}」也会喜欢」→ 空），与 RN cleanTemplateText 一致。
    private func cleanTemplate(_ text: String) -> String {
        text.contains("{") || text.contains("}") ? "" : text
    }

    /// Feed 卡片的 id 是纯数字推荐 id，不是真 songmid（字母数字混合 8~40 位）。
    static func looksLikeSongmid(_ v: String) -> Bool {
        guard !v.isEmpty, v.range(of: "^[A-Za-z0-9]{8,40}$", options: .regularExpression) != nil else { return false }
        return v.range(of: "^\\d{8,}$", options: .regularExpression) == nil
    }

    // MARK: - musicu.fcg helper

    /// 普通 musicu.fcg GET 调用（RN 里这些模块实际游客态可用，无需 ag-1 加密）。
    /// 登录接口（如个性化 Feed）必须带 cookie/uin，且 comm 里要有 uin + g_tk，
    /// 否则 QQ 服务端按游客处理，返回的是通用推荐而非账号个性化内容。
    private func musicu(_ payload: [String: Any], cookie: String = "", uin: String = "") async throws -> [String: Any] {
        // 带 cookie 时补 comm 块（对齐 RN callMusicsFcg）：g_tk 由 skey 类 cookie 计算。
        var body = payload
        if !cookie.isEmpty {
            let gtk = Self.computeGtk(from: cookie)
            let cleanUin = uin.replacingOccurrences(of: "^[a-zA-Z]+", with: "", options: .regularExpression)
            body = ["comm": [
                "format": "json",
                "ct": 6, "cv": 100000, "platform": "wk_v17",
                "uid": "",
                "guid": Self.guid(from: cookie),
                "inCharset": "utf-8", "outCharset": "utf-8",
                "notice": 0, "needNewCode": 1,
                "uin": cleanUin.isEmpty ? uin : cleanUin,
                "g_tk_new_20200303": gtk, "g_tk": gtk,
            ]]
            for (k, v) in payload { body[k] = v }
        }
        let jsonData = try JSONSerialization.data(withJSONObject: body)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""
        let encoded = jsonString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        var req = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=\(encoded)")!)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        if !cookie.isEmpty {
            // 完整透传登录 cookie（含 qm_keyst 等鉴权键），再补 uin 键。
            var c = cookie
            if !uin.isEmpty {
                c += (c.hasSuffix(";") ? "" : ";") + "uin=\(uin); qqmusic_uin=\(uin)"
            }
            req.setValue(c, forHTTPHeaderField: "Cookie")
        }
        let (data, _) = try await URLSession.shared.data(for: req)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return json }
        throw URLError(.cannotParseResponse)
    }

    /// RN getCsrc：g_tk = skey 哈希（5381 基数 ×33 累加），无 skey 时 5381。
    private static func computeGtk(from cookie: String) -> Int {
        // cookie 可能含重复键（QQ 常见），不能用 uniqueKeysWithValues（会崩）。
        var dict: [String: String] = [:]
        for p in cookie.split(separator: ";") {
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { dict[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces) }
        }
        let skeyLike = dict["p_skey"] ?? dict["skey"] ?? dict["qm_keyst"] ?? dict["qqmusic_key"] ?? ""
        guard !skeyLike.isEmpty else { return 5381 }
        var hash: Int = 5381
        for ch in skeyLike.unicodeScalars {
            hash = (hash &+ (hash << 5)) &+ Int(ch.value)
        }
        return hash & 0x7FFFFFFF
    }

    /// guid：优先 cookie 里的 qqmusic_guid，否则生成稳定伪随机串。
    private static func guid(from cookie: String) -> String {
        if let range = cookie.range(of: "qqmusic_guid=([^;]*)", options: .regularExpression) {
            return String(cookie[range]).replacingOccurrences(of: "qqmusic_guid=", with: "")
        }
        return String(format: "%08x%08x%08x%08x", arc4random(), arc4random(), arc4random(), arc4random())
    }

    private func formatCount(_ n: Double) -> String {
        if n >= 100_000_000 { return String(format: "%.1f亿", n / 100_000_000) }
        if n >= 10_000 { return String(format: "%.1f万", n / 10_000) }
        return "\(Int(n))"
    }

    // MARK: - Song parsing

    private func parseSong(_ d: [String: Any]) -> Song? {
        let mid = str(d["songmid"]) ?? str(d["mid"]) ?? ""
        let songid = str(d["songid"]) ?? str(d["id"]) ?? ""
        let title = str(d["songname"]) ?? str(d["title"]) ?? str(d["name"]) ?? ""
        if title.isEmpty { return nil }
        let artist = (d["singer"] as? [[String: Any]])?
            .compactMap { str($0["name"]) }.joined(separator: "、") ?? str(d["artist"]) ?? "未知歌手"
        let album = str(d["albumname"]) ?? str(d["album"]) ?? ""
        let albumMid = str(d["albummid"]) ?? ""
        var cover = ""
        if !albumMid.isEmpty {
            cover = "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg"
        }
        if cover.isEmpty, let albumID = d["albumid"] {
            cover = "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumID).jpg"
        }
        let interval = Int(double(d["interval"]))
        return Song(
            id: "tx_\(mid.isEmpty ? songid : mid)",
            source: "tx",
            songmid: mid,
            songid: songid,
            title: clean(title),
            artist: clean(artist),
            album: clean(album),
            cover: cover,
            coverHD: cover,
            interval: interval
        )
    }

    // MARK: - Playable URL (vkey)

    /// Resolve a playable URL. Uses the same `req_0` + `filename` vkey protocol
    /// as the RN app: the `filename` (bitrate prefix) is mandatory — without it
    /// most songs return an empty purl, which is why playback silently failed.
    /// Falls back through qualities: requested → 320k → 128k, so an unavailable
    /// high bitrate never leaves the user with no audio.
    func playableURL(for song: Song, quality: Quality = .high) async throws -> String? {
        let songmid = song.songmid
        guard !songmid.isEmpty else { return nil }

        let order: [Quality] = {
            switch quality {
            case .hiRes:  return [.hiRes, .lossless, .high, .standard]
            case .lossless: return [.lossless, .high, .standard]
            case .high:   return [.high, .standard]
            case .standard: return [.standard, .high]
            }
        }()
        for q in order {
            if let url = try await vkeyURL(songmid: songmid, quality: q) { return url }
        }
        return nil
    }

    private func vkeyURL(songmid: String, quality: Quality) async throws -> String? {
        let filename: String
        switch quality {
        case .standard: filename = "C400\(songmid).m4a"
        case .high:     filename = "M800\(songmid).m4a"
        case .lossless: filename = "F000\(songmid).flac"
        case .hiRes:    filename = "F000\(songmid).flac"
        }
        let payload: [String: Any] = [
            "comm": ["format": "json", "uin": 0, "ct": 24, "cv": 0],
            "req_0": [
                "module": "vkey.GetVkeyServer",
                "method": "CgiGetVkey",
                "param": [
                    "guid": "10000",
                    "loginflag": 1,
                    "platform": "20",
                    "songmid": [songmid],
                    "songtype": [0],
                    "uin": "0",
                    "filename": [filename]
                ]
            ]
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""
        let encoded = jsonString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let url = "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=\(encoded)"
        let json = try await getJSON(url)
        guard let reqObj = json["req_0"] as? [String: Any],
              let data = reqObj["data"] as? [String: Any],
              let infos = data["midurlinfo"] as? [[String: Any]],
              let purl = infos.first?["purl"] as? String, !purl.isEmpty else { return nil }
        let hosts = (data["sip"] as? [String] ?? ["http://aqqmusic.tc.qq.com/"])
            .map { $0.replacingOccurrences(of: "http://", with: "https://") }
        let ordered = hosts.sorted { $0.hasPrefix("https") && !$1.hasPrefix("https") }
        return (ordered.first ?? "") + purl
    }

    // MARK: - Lyrics

    func lyrics(for song: Song) async throws -> [LyricLine] {
        let mid = song.songmid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? song.songmid
        let url = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?format=json&nobase64=1&g_tk=5381&loginUin=0&hostUin=0&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq&needNewCode=0&songmid=\(mid)"
        let json = try await getJSON(url)
        guard let lrc = str(json["lyric"]) as String?, !lrc.isEmpty else { return [] }
        return Self.parseLRC(lrc)
    }

    static func parseLRC(_ lrc: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        let pattern = "\\[(\\d{1,2}):(\\d{2}(?:\\.\\d+)?)\\]"
        let regex = try? NSRegularExpression(pattern: pattern)
        for raw in lrc.split(separator: "\n") {
            let line = String(raw)
            guard let match = regex?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let minRange = Range(match.range(at: 1), in: line),
                  let secRange = Range(match.range(at: 2), in: line),
                  let m = Double(line[minRange]), let s = Double(line[secRange]) else { continue }
            // text is everything after the last ] of the timestamp tag
            var text = line
            if let lastBracket = line.lastIndex(of: "]") {
                text = String(line[line.index(after: lastBracket)...])
            }
            if text.isEmpty { continue }
            lines.append(LyricLine(time: m * 60 + s, text: text))
        }
        return lines.sorted { $0.time < $1.time }
    }

    // MARK: - Helpers

    private func str(_ v: Any?) -> String? {
        guard let v else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
    private func double(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) ?? 0 }
        return 0
    }
    private func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
}
