import datatypes;
import utils;

import std.algorithm;
import std.array;
import std.functional;
import std.sumtype : match;
import std.stdio;
import std.string;
import std.traits;
import std.typecons;
import etc.c.sqlite3;

import core.time            : Duration;
import std.datetime.systime : SysTime;

enum DATABASE_VERSION = 1;

// TODO: (Code Quality) Use this everywhere
// TODO: (Reliability) Test this against the database when starting the app
enum string[] beatmapTableFields = [
    "beatmapId",
    "beatmapSetId",
    "rankedStatus",
    "submittedDate",
    "rankedDate",
    "updatedDate",
    "bpm",
    "starRating",
    "lastStarRatingUpdate",
    "ruleset",
    "length",
    "drainLength",
    "difficultyName",
    "hitObjectCount",
    "holdObjectCount",
    "bonusObjectCount",
    "maxCombo"
];

private int[string] beatmapTableFieldIndexes;

/// This also frees the memory associated with the error message
private void printError(char *zErrMsg) {
    scope(exit) sqlite3_free(zErrMsg);
    writefln("SQL error: %s", zErrMsg.fromStringz());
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

sqlite3_stmt* prepareStatementFromString(sqlite3* db, string s) {
    sqlite3_stmt* stmt = null;
    const char* statementSql = s.toStringz();
    if (sqlite3_prepare_v2(db, statementSql, s.ilength + 1, &stmt, null) != SQLITE_OK) {
        throw new Exception(format("Error preparing statement :\n%s\n\nError Message :\n%s",
                                   s, sqlite3_errmsg(db).fromStringz()));
    }
    return stmt;
}

void createDatabase(sqlite3* db) {
    char* zErrMsg = null;
    int rc;

    // Stockage de la version de base de données

    rc = sqlite3_exec(db,
        q{ CREATE TABLE IF NOT EXISTS storage(key TEXT PRIMARY KEY, value ANYTHING) },
        &callback, null, &zErrMsg
    );
    if (rc != SQLITE_OK) printError(zErrMsg);

    rc = sqlite3_exec(db, q{ SELECT * FROM storage WHERE key = "version" }, &callback, null, &zErrMsg);
    if (rc != SQLITE_OK) printError(zErrMsg);

    sqlite3_stmt* stmt = prepareStatementFromString(db, q{
        INSERT INTO storage VALUES ("version", @versionValue)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value;
    });

    int versionValueParameterIndex = sqlite3_bind_parameter_index(stmt, "@versionValue".toStringz());
    sqlite3_bind_int(stmt, versionValueParameterIndex, DATABASE_VERSION);
    loop: for (;;) {
        rc = sqlite3_step(stmt);
        switch (rc) {
            case SQLITE_ROW:
                writeln("user_version : ", sqlite3_column_int(stmt, 0));
                break;
            case SQLITE_DONE: break loop;
            default:
                writefln("Error : got unexpected result code %d while executing statment %s\n",
                         rc, sqlite3_expanded_sql(stmt).fromStringz());
                writefln("sqlite3 error : %s", sqlite3_errmsg(db).fromStringz());
                break loop;
        }
    }

    rc = sqlite3_exec(db, q{ SELECT * FROM storage WHERE key = "version" }, &callback, null, &zErrMsg);
    if (rc != SQLITE_OK) printError(zErrMsg);

    // Enregistrement des maps
    // Duration : nombre de secondes
    // SysTime : convertir avec SysTime.toISOExtString et stocker le string dans une colonne TEXT
    // Ruleset et RankedStatus : convertir en int
    // ObjectCounts : stocker 3 entiers : "hitObjectCount", "holdObjectCount", "bonusObjectCount"
    // liste de mappers : besoin d'une table à mettre à jour en conséquence
    //                    mappers(userId INTEGER, username TEXT, beatmapId INTEGER) STRICT

    auto createBeatmapTableQuery = q{
        CREATE TABLE IF NOT EXISTS beatmaps(
            beatmapId            INTEGER PRIMARY KEY, /* int          beatmapId; */
            beatmapSetId         INTEGER,             /* int          beatmapSetId; */
            rankedStatus         INTEGER,             /* RankedStatus rankedStatus; */
            submittedDate        TEXT,                /* SysTime      submittedDate; */
            rankedDate           TEXT,                /* SysTime      rankedDate; */
            updatedDate          TEXT,                /* SysTime      updatedDate; */
            bpm                  REAL,                /* float        bpm; */
            starRating           REAL,                /* float        starRating; */
            lastStarRatingUpdate TEXT,                /* SysTime      lastStarRatingUpdate; */
            ruleset              INTEGER,             /* Ruleset      ruleset; */
            length               INTEGER,             /* Duration     length; */
            drainLength          INTEGER,             /* Duration     drainLength; */
            difficultyName       TEXT,                /* string       difficultyName; */
            hitObjectCount       INTEGER,             /* ObjectCounts objectCounts; */
            holdObjectCount      INTEGER,
            bonusObjectCount     INTEGER,
            maxCombo             INTEGER              /* int          maxCombo; */
        ) STRICT;
    }.toStringz();

    rc = sqlite3_exec(db, createBeatmapTableQuery, &callback, null, &zErrMsg);
    if (rc != SQLITE_OK) printError(zErrMsg);

    // Create Mapper Table

    auto createMapperTableQuery = q{
        CREATE TABLE IF NOT EXISTS mapperBeatmaps(
            userId    INTEGER,
            username  TEXT,
            beatmapId INTEGER
        ) STRICT;
    }.toStringz();

    rc = sqlite3_exec(db, createMapperTableQuery, &callback, null, &zErrMsg);
    if (rc != SQLITE_OK) printError(zErrMsg);

    // Create Passes Table

    auto createPassesTableQuery = q{
        CREATE TABLE IF NOT EXISTS passes(
            userId    INTEGER, /* int     userId; */
            beatmapId INTEGER, /* int     beatmapId; */
            ruleset   INTEGER  /* Ruleset ruleset; */
        ) STRICT;
    }.toStringz();

    rc = sqlite3_exec(db, createPassesTableQuery, &callback, null, &zErrMsg);
    if (rc != SQLITE_OK) printError(zErrMsg);
}

void insertBeatmap(sqlite3* db, Beatmap beatmap) {
    enum insertBeatmapQuery = {
        string query = q{
            INSERT OR REPLACE INTO beatmaps(
        };

        query ~= beatmapTableFields.join(",");

        query ~= q{
            ) VALUES (
        };

        query ~= beatmapTableFields.map!(s => "@" ~ s).join(",");

        query ~= q{
            );
        };
        return query;
    }();

    sqlite3_stmt* insertBeatmapStmt = prepareStatementFromString(db, insertBeatmapQuery);
    scope(exit) sqlite3_finalize(insertBeatmapStmt);

    beatmapTableFieldIndexes = beatmapTableFields.map!((fieldName) {
        string parameterName = "@" ~ fieldName;
        return tuple(fieldName, sqlite3_bind_parameter_index(insertBeatmapStmt, parameterName.toStringz()));
    }).assocArray;

    foreach (field; beatmapTableFields) {
        int indexInQuery = beatmapTableFieldIndexes[field];
        final switch (field) {
            case "beatmapId":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.beatmapId);
                break;
            case "beatmapSetId":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.beatmapSetId);
                break;
            case "rankedStatus":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.rankedStatus);
                break;
            case "submittedDate":
                string submittedDate = beatmap.submittedDate.toISOExtString();
                sqlite3_bind_text(
                    insertBeatmapStmt, indexInQuery,
                    submittedDate.ptr, cast(int)submittedDate.length,
                    SQLITE_TRANSIENT
                );
                break;
            case "rankedDate":
                string rankedDate = beatmap.rankedDate.toISOExtString();
                sqlite3_bind_text(
                    insertBeatmapStmt, indexInQuery,
                    rankedDate.ptr, cast(int)rankedDate.length,
                    SQLITE_TRANSIENT
                );
                break;
            case "updatedDate":
                string updatedDate = beatmap.updatedDate.toISOExtString();
                sqlite3_bind_text(
                    insertBeatmapStmt, indexInQuery,
                    updatedDate.ptr, cast(int)updatedDate.length,
                    SQLITE_TRANSIENT
                );
                break;
            case "bpm":
                sqlite3_bind_double(insertBeatmapStmt, indexInQuery, beatmap.bpm);
                break;
            case "starRating":
                sqlite3_bind_double(insertBeatmapStmt, indexInQuery, beatmap.starRating);
                break;
            case "lastStarRatingUpdate":
                string lastStarRatingUpdateDate = beatmap.lastStarRatingUpdate.toISOExtString();
                sqlite3_bind_text(
                    insertBeatmapStmt, indexInQuery,
                    lastStarRatingUpdateDate.ptr, cast(int)lastStarRatingUpdateDate.length,
                    SQLITE_TRANSIENT
                );
                break;
            case "ruleset":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.ruleset);
                break;
            case "length":
                sqlite3_bind_int64(insertBeatmapStmt, indexInQuery, beatmap.length.total!"seconds");
                break;
            case "drainLength":
                sqlite3_bind_int64(insertBeatmapStmt, indexInQuery, beatmap.drainLength.total!"seconds");
                break;
            case "difficultyName":
                sqlite3_bind_text(
                    insertBeatmapStmt, indexInQuery,
                    beatmap.difficultyName.ptr, cast(int)beatmap.difficultyName.length,
                    SQLITE_TRANSIENT
                );
                break;
            case "hitObjectCount":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.objectCounts.match!(
                    (OsuObjectCounts   o) => o.circleCount,
                    (TaikoObjectCounts o) => o.hitCount,
                    (CatchObjectCounts o) => o.fruitCount,
                    (ManiaObjectCounts o) => o.noteCount,
                ));
                break;
            case "holdObjectCount":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.objectCounts.match!(
                    (OsuObjectCounts   o) => o.sliderCount,
                    (TaikoObjectCounts o) => o.drumrollCount,
                    (CatchObjectCounts o) => o.juiceCount,
                    (ManiaObjectCounts o) => o.holdNoteCount,
                ));
                break;
            case "bonusObjectCount":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.objectCounts.match!(
                    (OsuObjectCounts   o) => o.spinnerCount,
                    (TaikoObjectCounts o) => o.swellCount,
                    (CatchObjectCounts o) => o.bananaCount,
                    (ManiaObjectCounts _) => 0,
                ));
                break;
            case "maxCombo":
                sqlite3_bind_int(insertBeatmapStmt, indexInQuery, beatmap.maxCombo);
                break;
        }
    }

    loop: for (int i = 0; ; i++) {
        int rc = sqlite3_step(insertBeatmapStmt);
        switch (rc) {
            case SQLITE_ROW:
                writefln("%d: %d", i, sqlite3_column_int(insertBeatmapStmt, 0));
                break;
            case SQLITE_DONE: break loop;
            default:
                writefln("Error : got unexpected result code %d while executing statment %s\n",
                         rc, sqlite3_expanded_sql(insertBeatmapStmt).fromStringz());
                writefln("sqlite3 error : %s", sqlite3_errmsg(db).fromStringz());
                break loop;
        }
    }
}

enum SqliteType {
    INTEGER,
    REAL,
    TEXT,
}

SqliteType fromString(string s) {
    with (SqliteType)
    final switch(s) {
        case "INTEGER": return INTEGER;
        case "REAL":    return REAL;
        case "TEXT":    return TEXT;
    }
}

bool typeMatchesSqliteType(T)(SqliteType sqliteType) {
    with (SqliteType)
    final switch(sqliteType) {
        case INTEGER: return is(T : int)    || is(T == Duration);
        case REAL:    return is(T : float);
        case TEXT:    return is(T : string) || is(T == SysTime);
    }
}

struct SqliteValue {
    SqliteType type;
    union {
        int intValue;
        float floatValue;
        string stringValue;
    };
}

struct Column {
    int id;
    SqliteType type;
    string name;
}

Column[] getSchema(sqlite3* db, string tableName) {
    sqlite3_stmt* stmt = prepareStatementFromString(db, q{
        SELECT * FROM pragma_table_info(@tableName);
    });
    scope(exit) sqlite3_finalize(stmt);

    int paramIndex = sqlite3_bind_parameter_index(stmt, "@tableName".toStringz());
    sqlite3_bind_text(
        stmt, paramIndex,
        tableName.ptr, cast(int)tableName.length,
        SQLITE_TRANSIENT
    );

    Column[] columns;

    loop: for (int i = 0; ; i++) {
        int rc = sqlite3_step(stmt);
        switch (rc) {
            case SQLITE_ROW:
                int id = sqlite3_column_int(stmt, 0);
                string typeName = sqlite3_column_text(stmt, 2).fromStringz().dup;
                string colName = sqlite3_column_text(stmt, 1).fromStringz().dup;
                // writefln(dedent!"
                //     Row %d:
                //         ID            %d
                //         Name          %s
                //         Type          %s
                //         Not Null      %d
                //         Default Value %s
                //         Primary Key   %d",
                //     i,
                //     id,
                //     colName,
                //     typeName,
                //     sqlite3_column_int(stmt, 3),
                //     sqlite3_column_text(stmt, 4).fromStringz().dup,
                //     sqlite3_column_int(stmt, 5),
                // );

                columns ~= Column(type: typeName.fromString(),
                                  name: colName,
                                  id:   id);
                break;
            case SQLITE_DONE: break loop;
            default:
                writefln("Error : got unexpected result code %d while executing statment %s\n",
                         rc, sqlite3_expanded_sql(stmt).fromStringz());
                writefln("sqlite3 error : %s", sqlite3_errmsg(db).fromStringz());
                break loop;
        }
    }
    return columns;
}

enum isProxy(T) = hasMember!(T, "expectedColumns") && hasMember!(T, "deserialize");

class Table(T) {
    sqlite3* db;
    string name;
    Column[] columns;

    this(sqlite3* db, string tableName) {
        this.db = db;
        columns = getSchema(db, tableName);
        name = tableName;

        assert(
            checkTypeMatchesTable(),
            "Type `" ~ T.stringof ~ "` doesn't match the schema of table `" ~ tableName ~ "`"
        );
    }

    void checkProxy(P)(ref int columnMatches) {
        foreach (colName, colType; P.expectedColumns) {
            long index = columns.countUntil!((Column col) => col.name == colName);
            if (index >= 0 && columns[index].type == colType) {
                columnMatches++;
            } else {
                writefln("Could not find expected column `%s` of proxy `%s`", colName, P.stringof);
            }
        }
    }

    bool checkTypeMatchesTable() {
        int totalMatches = 0;
        static foreach (memberName; __traits(allMembers, T)) {{
            alias member = __traits(getMember, T, memberName);
            alias MemberType = typeof(member);
            static if (!isSomeFunction!MemberType) {
                alias attributes = __traits(getAttributes, member);
                enum hasProxy = attributes.length > 0 && isProxy!(attributes[0]);
                static if (hasProxy) {
                    alias Proxy = attributes[0];
                    checkProxy!Proxy(totalMatches);
                } else {
                    long index = columns.countUntil!((Column col) => col.name == memberName);
                    if (index >= 0) {
                        if (typeMatchesSqliteType!MemberType(columns[index].type)) totalMatches++;
                    }
                }
            }
        }}
        writefln("Type matches : %d / %d", totalMatches, columns.length);
        return totalMatches == columns.length;
    }

    /+
        Runtime type object thing
        SqliteValue[string]
        [
            "beatmapId": SqliteValue { .type = INTEGER, .value = union { .intValue = 271 } },
            ...
        ]

        Pour le type objectCounts:

        class ObjectCountsProxy : Proxy!ObjectCounts {
            static string[] columnNames = ["hitObjectCount", "holdObjectCount", "bonusObjectCount"];
            static ObjectCounts deserialize(SqliteValue[string] rowValues) {
                faireUnTrucAvec(rowValues);
            }
        }

        Sur le type Beatmap:

        ObjectCountsProxy
        ObjectCounts objectCounts;
    +/

    SqliteValue[string] getRowValues(sqlite3_stmt* stmt) {
        SqliteValue[string] result;
        foreach (index, column; columns) {
            with(SqliteType)
            final switch(column.type) {
                case INTEGER:
                    result[column.name] = SqliteValue(
                        type: INTEGER,
                        intValue: sqlite3_column_int(stmt, cast(int)index),
                    );
                    break;
                case REAL:
                    result[column.name] = SqliteValue(
                        type: REAL,
                        floatValue: sqlite3_column_double(stmt, cast(int)index),
                    );
                    break;
                case TEXT:
                    result[column.name] = SqliteValue(
                        type: TEXT,
                        stringValue: sqlite3_column_text(stmt, cast(int)index).fromStringz().dup,
                    );
                    break;
            }
        }
        return result;
    }

    T deserializeRow(SqliteValue[string] rowValues) {
        import core.time;

        T result;
        static foreach (memberName; __traits(allMembers, T)) {{
            alias member = __traits(getMember, result, memberName);
            alias MemberType = typeof(member);
            static if (!isSomeFunction!MemberType) {
                alias attributes = __traits(getAttributes, member);
                enum hasProxy = attributes.length > 0 && isProxy!(attributes[0]);
                static if (hasProxy) {
                    alias Proxy = attributes[0];
                    __traits(getMember, result, memberName) = Proxy.deserialize(rowValues);
                } else {
                    long index = columns.countUntil!((Column col) => col.name == memberName);
                    assert(index >= 0, "Error while looking for column `" ~ memberName ~ "` in table `" ~ name ~ "`");
                    static if (is(MemberType : int)) {
                        __traits(getMember, result, memberName) = cast(MemberType)rowValues[memberName].intValue;
                    } else static if (is(MemberType == float)) {
                        __traits(getMember, result, memberName) = rowValues[memberName].floatValue;
                    } else static if (is(MemberType == string)) {
                        __traits(getMember, result, memberName) = rowValues[memberName].stringValue;
                    } else static if (is(MemberType == Duration)) {
                        __traits(getMember, result, memberName) = seconds(rowValues[memberName].intValue);
                    } else static if (is(MemberType == SysTime)) {
                        __traits(getMember, result, memberName) = SysTime.fromISOExtString(rowValues[memberName].stringValue);
                    } else {
                        static assert(false, "Member Type `" ~ MemberType.stringof ~ "` not supported");
                    }
                }
            }
        }}
        return result;
    }

    T[] all() {
        sqlite3_stmt* stmt = prepareStatementFromString(db, "SELECT * FROM " ~ name ~ ";");
        scope(exit) sqlite3_finalize(stmt);

        T[] result;

        loop: for (int i = 0; ; i++) {
            int rc = sqlite3_step(stmt);
            switch (rc) {
                case SQLITE_ROW:
                    result ~= deserializeRow(getRowValues(stmt));
                    break;
                case SQLITE_DONE: break loop;
                default:
                    writefln("Error : got unexpected result code %d while executing statment %s\n",
                             rc, sqlite3_expanded_sql(stmt).fromStringz());
                    writefln("sqlite3 error : %s", sqlite3_errmsg(db).fromStringz());
                    break loop;
            }
        }
        return result;
    }

    void insert(T[] items) {
        string insertQuery = "INSERT OR REPLACE INTO " ~ name ~ "(\n";
        insertQuery ~= columns.map!(c => "\t" ~ c.name).join(",\n");
        insertQuery ~= "\n) VALUES (\n";
        insertQuery ~= columns.map!(c => "\t@" ~ c.name).join(",\n");
        insertQuery ~= "\n);";

        sqlite3_stmt* insertStmt = prepareStatementFromString(db, insertQuery);
        scope(exit) sqlite3_finalize(insertStmt);

        int[string] parameterIndexes = columns.map!((Column c) {
            string parameterName = "@" ~ c.name;
            return tuple(c.name, sqlite3_bind_parameter_index(insertStmt, parameterName.toStringz()));
        }).assocArray;

        {
            char* zErrMsg = null;
            int rc = sqlite3_exec(db, "BEGIN", &callback, null, &zErrMsg);
            if (rc != SQLITE_OK) printError(zErrMsg);
        }

        foreach(item; items) {
            static foreach (memberName; __traits(allMembers, T)) {{
                alias member = __traits(getMember, item, memberName);
                alias MemberType = typeof(member);
                static if (!isSomeFunction!MemberType) {
                    alias attributes = __traits(getAttributes, member);
                    enum hasProxy = attributes.length > 0 && isProxy!(attributes[0]);
                    static if (hasProxy) {
                        alias Proxy = attributes[0];
                        Proxy.serialize(item, insertStmt, parameterIndexes);
                    } else {
                        long index = columns.countUntil!((Column col) => col.name == memberName);
                        assert(index >= 0, "Error while looking for column `" ~ memberName ~ "` in table `" ~ name ~ "`");
                        static if (is(MemberType : int)) {
                            sqlite3_bind_int(insertStmt, parameterIndexes[memberName], __traits(getMember, item, memberName));
                        } else static if (is(MemberType == float)) {
                            sqlite3_bind_double(insertStmt, parameterIndexes[memberName], __traits(getMember, item, memberName));
                        } else static if (is(MemberType == string)) {
                            sqlite3_bind_text(
                                insertStmt, parameterIndexes[memberName],
                                __traits(getMember, item, memberName).ptr, __traits(getMember, item, memberName).ilength,
                                SQLITE_TRANSIENT
                            );
                        } else static if (is(MemberType == Duration)) {
                            sqlite3_bind_int64(insertStmt, parameterIndexes[memberName],
                                __traits(getMember, item, memberName).total!"seconds");
                        } else static if (is(MemberType == SysTime)) {
                            string dateString = __traits(getMember, item, memberName).toISOExtString();
                            sqlite3_bind_text(
                                insertStmt, parameterIndexes[memberName],
                                dateString.ptr, dateString.ilength,
                                SQLITE_TRANSIENT
                            );
                        } else {
                            static assert(false, "Member Type `" ~ MemberType.stringof ~ "` not supported");
                        }
                    }
                }
            }}

            loop: for (int i = 0; ; i++) {
                int rc = sqlite3_step(insertStmt);
                switch (rc) {
                    case SQLITE_ROW:
                        writefln("%d: %d", i, sqlite3_column_int(insertStmt, 0));
                        break;
                    case SQLITE_DONE: break loop;
                    default:
                        writefln("Error : got unexpected result code %d while executing statment %s\n",
                                 rc, sqlite3_expanded_sql(insertStmt).fromStringz());
                        writefln("sqlite3 error : %s", sqlite3_errmsg(db).fromStringz());
                        break loop;
                }
            }
            sqlite3_reset(insertStmt);
        }
        {
            char* zErrMsg = null;
            int rc = sqlite3_exec(db, "COMMIT", &callback, null, &zErrMsg);
            if (rc != SQLITE_OK) printError(zErrMsg);
        }
    }
}
