import database;
import datatypes;
import deserialize;

import std.conv;
import std.datetime;
import std.json;
import std.stdio;
import std.string;
import std.sumtype;
import std.typecons;
import core.thread;
import etc.c.sqlite3;

import requests;

struct Settings {
    string clientSecret;
    string apiV1Key;
}

void parseSettings(string fileName, out Settings settings) {
    File settingsFile = File(fileName, "r");
    string[string] fileContents;
    while (!settingsFile.eof()) {
        string line = settingsFile.readln();
        if (line.indexOf("=") < 0) continue;
        string key = line[0 .. line.indexOf("=")].strip();
        string value = line[line.indexOf("=") + 1 .. $].strip(); // Fucking newline
        fileContents[key] = value;
    }
    foreach (string member; __traits(allMembers, typeof(settings))) {
        __traits(getMember, settings, member) = fileContents[member];
    }
}

extern (C)
int callback(void *notUsed, int argc, char **argv, char **azColName) {
    int i;
    for (i = 0; i < argc; i++) {
        printf("%s = %s\n", azColName[i], argv[i] ? argv[i] : "NULL");
    }
    printf("\n");
    return 0;
}

struct TokenResponse {
    int expires_in;
    string access_token;
    string token_type;
}

Beatmap[] getAllBeatmaps(string apiKey) {
    import apiv1;
    apiv1.Beatmap[] beatmaps;
    string currentQueryDate = "2007-10-06";
    // string currentQueryDate = "2021-12-30"; // Invalid Max combo
    // string currentQueryDate = "2026-06-01";
    enum PAGE_SIZE = 500;
    bool finished = false;
    int total = 0;
    while (!finished) {
        writef("%s: requesting maps from date %s...", __FUNCTION__, currentQueryDate);
        Beatmap[] response = getBeatmaps(apiKey, since: currentQueryDate, limit: PAGE_SIZE);
        string lastAddedDate = currentQueryDate;
        string lastSeenDate = currentQueryDate;
        size_t lastSeenDateIndex = 0;
        int processed = 0;
        if (response.length < PAGE_SIZE) {
            processed = cast(int)response.length;
            foreach(beatmap; response) beatmaps ~= beatmap;
            finished = true;
        } else {
            foreach (index, beatmap; response) {
                if (beatmap.approved_date != lastSeenDate) {
                    // writefln("new date %s => %s", lastSeenDate, beatmap.approved_date);
                    foreach (b; response[lastSeenDateIndex..index]) {
                        beatmaps ~= b;
                    }
                    processed += index - lastSeenDateIndex;
                    lastAddedDate = lastSeenDate;
                    lastSeenDate = beatmap.approved_date;
                    lastSeenDateIndex = index;
                }
            }
        }
        total += processed;
        writefln("\t Added %3d maps, %6d Total", processed, total);
        currentQueryDate = lastAddedDate;
        Thread.sleep(1.seconds);
    }

    datatypes.Beatmap[] result;

    foreach (b; beatmaps) {
        auto beatmap = b.toBeatmap;
        if (beatmap.isError) {
            writeln(b.beatmap_id, " : ", beatmap.error);
        } else {
            result ~= beatmap.value;
        }
    }
    return result;
}

int main(string[] argv) {
    Settings settings = void;
    parseSettings("settings.ini", settings);

    /+
    sqlite3* db;
    scope(exit) sqlite3_close(db);
    if (sqlite3_open("osuw.db", &db)) {
        writefln("Can't open database: %s", sqlite3_errmsg(db).fromStringz());
        return 1;
    }

    createDatabase(db);

    auto beatmapsTable = new Table!Beatmap(db, "beatmaps");

    Beatmap[] beatmaps = getAllBeatmaps(settings.apiV1Key);

    writefln("Fetched %d beatmaps\n", beatmaps.length);

    SysTime then = Clock.currTime();
    beatmapsTable.insert(beatmaps);
    SysTime now = Clock.currTime();

    long storedBeatmapCount = beatmapsTable.all().length;
    writefln("\nStored %d beatmaps in database in %s (%d maps per second)\n", storedBeatmapCount, now - then,
        cast(int)(cast(float)storedBeatmapCount / cast(float)((now - then).total!"nsecs") * 1e9));
    +/

    Request request = Request();
    request.addHeaders([
        "Accept": "application/json",
        "Content-Type": "application/x-www-form-urlencoded",
    ]);
    request.keepAlive = false;
    Response response = request.post(
        "https://osu.ppy.sh/oauth/token",
        queryParams(
            "client_id",     6522, // TODO: parse this from the config file
            "client_secret", settings.clientSecret,
            "grant_type",    "client_credentials",
            "scope",         "public",
        ),
    );

    JSONValue responseData = parseJSON(response.responseBody.to!string);
    TokenResponse tokenResponse = void;
    string err;
    if (!deserializeJson!TokenResponse(responseData, tokenResponse, err)) {
        writeln(err);
    }

    /+
        curl "https://osu.ppy.sh/api/[version]/[endpoint]"
          -H "Authorization: Bearer {{token}}"
    +/

    // https://osu.ppy.sh/beatmapsets/2654516#osu/6043149

    (){

        auto params = queryParams(
            "no_diff_reduction", false,
            "ruleset_id",        0,
        );

        int[] mapsets = [1, 3, 16, 18, 23, 24, 25, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 54, 55, 56, 57, 58, 59, 60, 62, 63, 64, 65, 66, 67, 70, 71, 72, 73];

        writefln("Running query for %d mapsets", mapsets.length);

        foreach (id; mapsets) {
            params ~= Tuple!(string, "key", string, "value")("beatmapset_ids[]", id.to!string);
        }

        Request request = Request();
        request.addHeaders([
            "Accept": "application/json",
            "Content-Type": "application/x-www-form-urlencoded",
            "Authorization": "Bearer " ~ tokenResponse.access_token,
        ]);
        request.keepAlive = false;
        Response response = request.get(
            "https://osu.ppy.sh/api/v2/users/9991650/beatmaps-passed",
            params,
        );
        JSONValue responseData = parseJSON(response.responseBody.to!string);
        writefln("Got a response with %d difficulties", responseData["beatmaps_passed"].array.length);
        // foreach (elem; responseData["beatmaps_passed"].array)
        // writeln(elem);
        // TokenResponse tokenResponse = void;
        // string err;
        // if (deserializeJson!TokenResponse(responseData, tokenResponse, err)) {
        //     writeln(tokenResponse);
        // } else {
        //     writeln(err);
        // }
    }();

    // getApiV1Beatmaps(settings.apiV1Key);
    return 0;
}
