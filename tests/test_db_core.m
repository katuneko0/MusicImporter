/*
 * MusicImporter Host Unit Tests (Foundation shim + system libsqlite3)
 * Uses verbatim CREATE TABLE DDL from device/schema-20261212.txt,
 * AFTER INSERT trigger creating default item_state row, .movpkg directory
 * template resolution, MP3/M4A/AAC playback fields, PID range allocation, and upserts.
 */

#import <Foundation/Foundation.h>
#import <sqlite3.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#import "MITypes.h"
#import "MILogger.h"
#import "MIBackupManager.h"
#import "MIHistoryManager.h"
#import "MISigningDetector.h"
#import "MIDBCore.h"

static int gPassCount = 0;
static int gFailCount = 0;

#define TEST_ASSERT(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "  [FAIL] %s (line %d): %s\n", __func__, __LINE__, (msg)); \
        gFailCount++; \
        return; \
    } \
} while (0)

#define TEST_PASS(name) do { \
    printf("  [PASS] %s\n", (name)); \
    gPassCount++; \
} while (0)

static NSString *MakeTempDir(NSString *prefix) {
    char tmpl[256];
    snprintf(tmpl, sizeof(tmpl), "/tmp/%s-XXXXXX", prefix.UTF8String);
    char *dir = mkdtemp(tmpl);
    assert(dir != NULL);
    return [NSString stringWithUTF8String:dir];
}

static void ExecSQLOrDie(sqlite3 *db, const char *sql) {
    char *err = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &err);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "SQL setup error (%d): %s\nSQL:\n%s\n", rc, err ?: "", sql);
        abort();
    }
}

static int64_t QueryInt64(NSString *dbPath, const char *sql) {
    sqlite3 *db = NULL;
    assert(sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK);
    sqlite3_stmt *stmt = NULL;
    assert(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK);
    int64_t val = -1;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        val = sqlite3_column_int64(stmt, 0);
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return val;
}

static BOOL QueryIsNull(NSString *dbPath, const char *sql) {
    sqlite3 *db = NULL;
    assert(sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK);
    sqlite3_stmt *stmt = NULL;
    assert(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK);
    BOOL isNull = NO;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        isNull = (sqlite3_column_type(stmt, 0) == SQLITE_NULL);
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return isNull;
}

static NSString *QueryText(NSString *dbPath, const char *sql) {
    sqlite3 *db = NULL;
    assert(sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK);
    sqlite3_stmt *stmt = NULL;
    assert(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK);
    NSString *val = nil;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *t = sqlite3_column_text(stmt, 0);
        if (t) val = [NSString stringWithUTF8String:(const char *)t];
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return val;
}

static int TableColumnCount(NSString *dbPath, const char *tableName) {
    sqlite3 *db = NULL;
    assert(sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK);
    char sql[128];
    snprintf(sql, sizeof(sql), "PRAGMA table_info(\"%s\");", tableName);
    sqlite3_stmt *stmt = NULL;
    assert(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK);
    int cnt = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) cnt++;
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return cnt;
}

static void SeedRealDeviceItem(sqlite3 *db,
                               int64_t itemPID,
                               const char *title,
                               const char *location,
                               const char *fmt,
                               int64_t codecType,
                               int64_t audioFormat,
                               int64_t playbackDuration,
                               int64_t baseLocationID,
                               int64_t remoteLocationID,
                               int isProtected,
                               int isSubscription,
                               int cloudStatus) {
    sqlite3_stmt *s = NULL;
    // item (38 cols, verbatim from device/schema-20261212.txt)
    const char *itemSQL =
        "INSERT INTO \"item\" VALUES ("
        "?, 8, 523986010112, 0, 33676873, 3066606649344, 7, 0, 37, "
        "67188080, 6128918331392, 36, 119631312, 3066606649344, 7, 0, 0, 37, 53391737, 2499670966272, 5, "
        "1, 1, 1, ?, ?, 0, 0, 0, 0, 0, 1, 0, 800972388, 0, 0, 0, 0);";
    assert(sqlite3_prepare_v2(db, itemSQL, -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    sqlite3_bind_int64(s, 2, baseLocationID);
    sqlite3_bind_int64(s, 3, remoteLocationID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // item_extra (34 cols)
    const char *extraSQL =
        "INSERT INTO item_extra VALUES ("
        "?, ?, ?, 1, 1, 128033.0, 2024, ?, 34025472, X'DEADBEEF', 0, 800972390, 1, 0, 0, 0, 120, 99999, "
        "'tmpl comment', 'tmpl grouping', 'tmpl desc', 'tmpl long desc', 'tmpl coll', 'tmpl copy', "
        "42, 0, 12, 'tmpl ver', 'tmpl dispver', 'Work', 'Mvt', 2, 1, 0);";
    assert(sqlite3_prepare_v2(db, extraSQL, -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    sqlite3_bind_text(s, 2, title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(s, 3, title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(s, 4, location, -1, SQLITE_TRANSIENT);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // item_playback (21 cols)
    const char *pbSQL =
        "INSERT INTO item_playback VALUES ("
        "?, ?, 256, ?, 0, 1, 'https://example.invalid/stream.m3u8', ?, 'Flat', ?, "
        "576, 1024, 999, 123, 0, -4, 44100.0, 100.0, 127900.0, 250, 1);";
    assert(sqlite3_prepare_v2(db, pbSQL, -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    sqlite3_bind_int64(s, 2, audioFormat);
    sqlite3_bind_int64(s, 3, codecType);
    sqlite3_bind_int64(s, 4, playbackDuration);
    sqlite3_bind_text(s, 5, fmt, -1, SQLITE_TRANSIENT);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // item_search (6 cols)
    assert(sqlite3_prepare_v2(db, "INSERT INTO item_search VALUES (?, 101, 202, 303, 0, 404);", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // item_stats (21 cols)
    assert(sqlite3_prepare_v2(db, "INSERT INTO item_stats VALUES (?, 100, 1, 'DL-ID-99', 12, 3, 1, 800970000, 800970001, 800970002, 1, 2, 1, 1, 45000.0, 1, 1, 2, 1, 0, 800970003);", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // item_store (62 cols)
    const char *storeSQL =
        "INSERT INTO item_store VALUES ("
        "?, 987654321, 10, 20, 30, 143462, 555, 666, 'purch-rp', 50, 'match-rp', ?, 15, 77, 1, 1, 60, 70, 80, "
        "?, 1, 1, 1, 2, 800970000, 800960000, 'ext-guid', 'https://f.invalid', 'https://art.invalid', 'xid', '256aac', "
        "3, 4, 'https://ext.invalid', 1, 99, 'org', 'sync-rp', 1, 777, 1, 1, 'radio-1', 'ad-1', 1, 1, 1, ?, 1, 1, "
        "'c-alb', 1, 'i.UC9', 888, 999, 1, 1, 'canon-i', 'canon-s', 'canon-sea', 'imm-url', 0);";
    assert(sqlite3_prepare_v2(db, storeSQL, -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    sqlite3_bind_int(s, 2, cloudStatus);
    sqlite3_bind_int(s, 3, isProtected);
    sqlite3_bind_int(s, 4, isSubscription);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // Restore seeded item columns AFTER item_store insert trigger, then insert item_state LAST
    assert(sqlite3_prepare_v2(db, "UPDATE \"item\" SET base_location_id = ?, remote_location_id = ?, in_my_library = 1 WHERE item_pid = ?;", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, baseLocationID);
    sqlite3_bind_int64(s, 2, remoteLocationID);
    sqlite3_bind_int64(s, 3, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // Upsert item_state (64 cols) LAST so AFTER INSERT/UPDATE triggers during seeding don't leave template clobbered
    assert(sqlite3_prepare_v2(db, "DELETE FROM item_state WHERE item_pid = ?;", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    const char *stateSQL =
        "INSERT INTO item_state VALUES ("
        "?, 'db-1', ?, 777, 15, 'p-1', 888, 'c-alb', 'c-art', 'rec-1', 'sp-1', 99887766, 'i.UC1', "
        "111, 222, 'prof-1', 333, 444, 555, 'rs-s', 'rs-h', 666, 'rs-e', 'cu-1', 'hc-1', 'ci-1', 'ly-1', "
        "0, 0, 'vnd-1', 'opq-1', 'vh-1', 1, 1, 0, 1, 1, 1, 0, 0, 1, 1, 8, ?, ?, "
        "1, 1, 'match-rp', 'purch-rp', 2, ?, 2, 0, 0, 0, 0, 0, 1, 0, 0, 1, 1, 1, 0);";
    assert(sqlite3_prepare_v2(db, stateSQL, -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    sqlite3_bind_int64(s, 2, itemPID);
    sqlite3_bind_text(s, 3, title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(s, 4, location, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(s, 5, isProtected);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // item_video (39 cols)
    assert(sqlite3_prepare_v2(db, "INSERT INTO item_video VALUES (?, 0, 0, 0, 0, '', '', '', '', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, '', 0, 0, '', 0, NULL, 0, 0, 0, 0, '', 0, 0, 0, '', '', '');", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // chapter (2 cols) & lyrics (7 cols)
    assert(sqlite3_prepare_v2(db, "INSERT INTO chapter VALUES (?, X'01020304');", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    assert(sqlite3_prepare_v2(db, "INSERT INTO lyrics VALUES (?, 12345, 67890, 'la la la', 1, 1, 1);", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);

    // entity_revision rows for itemPID
    assert(sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO entity_revision (entity_pid, deleted, class, revision_type) VALUES (?, 0, 1, 0);", -1, &s, NULL) == SQLITE_OK);
    sqlite3_bind_int64(s, 1, itemPID);
    assert(sqlite3_step(s) == SQLITE_DONE);
    sqlite3_finalize(s);
}

static void BuildDeviceDDLFixture(NSString *dbPath, BOOL withInsertTriggers, BOOL includeBrokenTriggerTable) {
    sqlite3 *db = NULL;
    assert(sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) == SQLITE_OK);

    // Verbatim CREATE TABLE statements from device/schema-20261212.txt
    const char *ddlSQL =
        "CREATE TABLE _MLDatabaseProperties (key TEXT PRIMARY KEY, value TEXT);"
        "CREATE TABLE account (dsid INTEGER PRIMARY KEY, apple_id TEXT NOT NULL DEFAULT '', alt_dsid TEXT NOT NULL DEFAULT '');"
        "CREATE TABLE \"album\" (album_pid INTEGER PRIMARY KEY, album TEXT NOT NULL DEFAULT '', sort_album TEXT, album_artist_pid INTEGER NOT NULL DEFAULT 0, representative_item_pid INTEGER NOT NULL DEFAULT 0, grouping_key BLOB, cloud_status INTEGER NOT NULL DEFAULT 0, user_rating INTEGER NOT NULL DEFAULT 0, liked_state INTEGER NOT NULL DEFAULT 0, all_compilations INTEGER NOT NULL DEFAULT 0, feed_url TEXT, season_number INTEGER NOT NULL DEFAULT 0, album_year INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, app_data BLOB, contains_classical_work INTEGER NOT NULL DEFAULT 0, date_played_local INTEGER NOT NULL DEFAULT 0, user_rating_is_derived INTEGER NOT NULL DEFAULT 0, sync_id INTEGER NOT NULL DEFAULT 0, classical_experience_available INTEGER NOT NULL DEFAULT 0, store_id INTEGER NOT NULL DEFAULT 0, cloud_library_id TEXT NOT NULL DEFAULT '', liked_state_changed_date INTEGER NOT NULL DEFAULT 0, editorial_notes TEXT NOT NULL DEFAULT '', date_released INTEGER NOT NULL DEFAULT 0, is_prerelease INTEGER NOT NULL DEFAULT 0, release_event_aux_info INTEGER NOT NULL DEFAULT 0, album_type INTEGER NOT NULL DEFAULT 1, content_timestamp INTEGER NOT NULL DEFAULT 0, expected_release_date INTEGER NOT NULL DEFAULT 0, cloud_channel_name TEXT NOT NULL DEFAULT '', is_followed INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE album_artist (album_artist_pid INTEGER PRIMARY KEY, album_artist TEXT NOT NULL DEFAULT '', sort_album_artist TEXT, grouping_key BLOB, cloud_status INTEGER NOT NULL DEFAULT 0, store_id INTEGER NOT NULL DEFAULT 0, representative_item_pid INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, app_data BLOB, sync_id INTEGER NOT NULL DEFAULT 0, cloud_universal_library_id TEXT NOT NULL DEFAULT '', classical_experience_available INTEGER NOT NULL DEFAULT 0, liked_state INTEGER NOT NULL DEFAULT 0, liked_state_changed_date INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0, sort_order_section INTEGER NOT NULL DEFAULT 0, name_order INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE artwork (artwork_token TEXT NOT NULL DEFAULT '', artwork_source_type INTEGER NOT NULL DEFAULT 0, relative_path TEXT NOT NULL DEFAULT '', artwork_type INTEGER NOT NULL DEFAULT 0, interest_data BLOB, artwork_variant_type INTEGER NOT NULL DEFAULT 0, UNIQUE (artwork_token, artwork_source_type, artwork_variant_type));"
        "CREATE TABLE \"artwork_token\" (entity_pid INTEGER NOT NULL DEFAULT 0, artwork_token TEXT NOT NULL DEFAULT '', artwork_source_type INTEGER NOT NULL DEFAULT 0, artwork_type INTEGER NOT NULL DEFAULT 0, entity_type INTEGER NOT NULL DEFAULT 0, artwork_variant_type INTEGER NOT NULL DEFAULT 0, primary_text_color TEXT NOT NULL DEFAULT '', secondary_text_color TEXT NOT NULL DEFAULT '', tertiary_text_color TEXT NOT NULL DEFAULT '', quaternary_text_color TEXT NOT NULL DEFAULT '', background_color TEXT NOT NULL DEFAULT '', gradient_text_color TEXT NOT NULL DEFAULT '', gradient_color TEXT NOT NULL DEFAULT '', gradient_size_start REAL NOT NULL DEFAULT -1, gradient_size_end REAL NOT NULL DEFAULT -1, UNIQUE (artwork_source_type, artwork_type, entity_pid, entity_type, artwork_variant_type));"
        "CREATE TABLE base_location (base_location_id INTEGER PRIMARY KEY, path TEXT NOT NULL);"
        "CREATE TABLE best_artwork_token (entity_pid INTEGER NOT NULL DEFAULT 0, entity_type INTEGER NOT NULL DEFAULT 0, artwork_type INTEGER NOT NULL DEFAULT 0, available_artwork_token TEXT NOT NULL DEFAULT '', fetchable_artwork_token TEXT NOT NULL DEFAULT '', fetchable_artwork_source_type INTEGER NOT NULL DEFAULT 0, artwork_variant_type INTEGER NOT NULL DEFAULT 0, UNIQUE (entity_pid, entity_type, artwork_type, artwork_variant_type));"
        "CREATE TABLE chapter (item_pid INTEGER PRIMARY KEY, chapter_data BLOB);"
        "CREATE TABLE composer (composer_pid INTEGER PRIMARY KEY, composer TEXT NOT NULL DEFAULT '', sort_composer TEXT, grouping_key BLOB, cloud_status INTEGER NOT NULL DEFAULT 0, representative_item_pid INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, sync_id INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE container (container_pid INTEGER PRIMARY KEY, distinguished_kind INTEGER NOT NULL DEFAULT 0, date_created INTEGER NOT NULL DEFAULT 0, date_modified INTEGER NOT NULL DEFAULT 0, date_played INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL DEFAULT '', name_order INTEGER NOT NULL DEFAULT 0, is_owner INTEGER NOT NULL DEFAULT 1, is_editable INTEGER NOT NULL DEFAULT 0, parent_pid INTEGER NOT NULL DEFAULT 0, contained_media_type INTEGER NOT NULL DEFAULT 0, workout_template_id INTEGER NOT NULL DEFAULT 0, is_hidden INTEGER NOT NULL DEFAULT 0, is_ignorable_itunes_playlist INTEGER NOT NULL DEFAULT 0, description TEXT, play_count_user INTEGER NOT NULL DEFAULT 0, play_count_recent INTEGER NOT NULL DEFAULT 0, liked_state INTEGER NOT NULL DEFAULT 0, smart_evaluation_order INTEGER NOT NULL DEFAULT 0, smart_is_folder INTEGER NOT NULL DEFAULT 0, smart_is_dynamic INTEGER NOT NULL DEFAULT 0, smart_is_filtered INTEGER NOT NULL DEFAULT 0, smart_is_genius INTEGER NOT NULL DEFAULT 0, smart_enabled_only INTEGER NOT NULL DEFAULT 0, smart_is_limited INTEGER NOT NULL DEFAULT 0, smart_limit_kind INTEGER NOT NULL DEFAULT 0, smart_limit_order INTEGER NOT NULL DEFAULT 0, smart_limit_value INTEGER NOT NULL DEFAULT 0, smart_reverse_limit_order INTEGER NOT NULL DEFAULT 0, smart_criteria BLOB, play_order INTEGER NOT NULL DEFAULT 0, is_reversed INTEGER NOT NULL DEFAULT 0, album_field_order INTEGER NOT NULL DEFAULT 0, repeat_mode INTEGER NOT NULL DEFAULT 0, shuffle_items INTEGER NOT NULL DEFAULT 0, has_been_shuffled INTEGER NOT NULL DEFAULT 0, filepath TEXT NOT NULL DEFAULT '', is_saveable INTEGER NOT NULL DEFAULT 0, is_src_remote INTEGER NOT NULL DEFAULT 0, is_ignored_syncing INTEGER NOT NULL DEFAULT 0, container_type INTEGER NOT NULL DEFAULT 0, is_container_type_active_target INTEGER NOT NULL DEFAULT 0, orig_date_modified INTEGER NOT NULL DEFAULT 0, store_cloud_id INTEGER NOT NULL DEFAULT 0, has_cloud_play_order INTEGER NOT NULL DEFAULT 0, cloud_global_id TEXT NOT NULL DEFAULT '', cloud_share_url TEXT NOT NULL DEFAULT '', cloud_is_public INTEGER NOT NULL DEFAULT 0, cloud_is_visible INTEGER NOT NULL DEFAULT 0, cloud_is_subscribed INTEGER NOT NULL DEFAULT 0, cloud_is_curator_playlist INTEGER NOT NULL DEFAULT 0, cloud_author_store_id INTEGER NOT NULL DEFAULT 0, cloud_author_display_name TEXT NOT NULL DEFAULT '', cloud_author_store_url TEXT NOT NULL DEFAULT '', cloud_min_refresh_interval INTEGER NOT NULL DEFAULT 0, cloud_last_update_time INTEGER NOT NULL DEFAULT 0, cloud_user_count INTEGER NOT NULL DEFAULT 0, cloud_global_play_count INTEGER NOT NULL DEFAULT 0, cloud_global_like_count INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, external_vendor_identifier TEXT NOT NULL DEFAULT '', external_vendor_display_name TEXT NOT NULL DEFAULT '', external_vendor_container_tag TEXT NOT NULL DEFAULT '', is_external_vendor_playlist INTEGER NOT NULL DEFAULT 0, sync_id INTEGER NOT NULL DEFAULT 0, cloud_is_sharing_disabled INTEGER NOT NULL DEFAULT 0, cloud_version_hash TEXT NOT NULL DEFAULT '', date_played_local INTEGER NOT NULL DEFAULT 0, cloud_author_handle TEXT NOT NULL DEFAULT '', cloud_universal_library_id TEXT NOT NULL DEFAULT '', should_display_index INTEGER NOT NULL DEFAULT 0, date_downloaded INTEGER NOT NULL DEFAULT 0, category_type_mask INTEGER NOT NULL DEFAULT 0, grouping_sort_key TEXT NOT NULL DEFAULT '', traits INTEGER NOT NULL DEFAULT 0, liked_state_changed_date INTEGER NOT NULL DEFAULT 0, is_collaborative INTEGER NOT NULL DEFAULT 0, collaborator_invite_options INTEGER NOT NULL DEFAULT 0, collaborator_permissions INTEGER NOT NULL DEFAULT 0, collaboration_invitation_link TEXT NOT NULL DEFAULT '', cover_artwork_recipe TEXT NOT NULL DEFAULT '', collaboration_invitation_url_expiration_date INTEGER NOT NULL DEFAULT 0 ,collaboration_join_request_pending INTEGER NOT NULL DEFAULT 0 ,collaborator_status INTEGER NOT NULL DEFAULT 0, edit_session_id TEXT NOT NULL DEFAULT '');"
        "CREATE TABLE container_item (container_item_pid INTEGER PRIMARY KEY, container_pid INTEGER NOT NULL DEFAULT 0, item_pid INTEGER NOT NULL DEFAULT 0, position INTEGER NOT NULL DEFAULT 0, uuid TEXT NOT NULL DEFAULT '', position_uuid TEXT NOT NULL DEFAULT '', occurrence_id TEXT NOT NULL DEFAULT '');"
        "CREATE TABLE \"entity_revision\" (revision INTEGER PRIMARY KEY, entity_pid INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, class INTEGER NOT NULL DEFAULT 0, revision_type INTEGER NOT NULL DEFAULT 0, UNIQUE(entity_pid, class, revision_type));"
        "CREATE TABLE genre (genre_id INTEGER PRIMARY KEY, genre TEXT NOT NULL DEFAULT '', grouping_key BLOB, cloud_status INTEGER NOT NULL DEFAULT 0, representative_item_pid INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, sync_id INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE \"item\" (item_pid INTEGER PRIMARY KEY, media_type INTEGER NOT NULL DEFAULT 0, title_order INTEGER NOT NULL DEFAULT 0, title_order_section INTEGER NOT NULL DEFAULT 0, item_artist_pid INTEGER NOT NULL DEFAULT 0, item_artist_order INTEGER NOT NULL DEFAULT 0, item_artist_order_section INTEGER NOT NULL DEFAULT 0, series_name_order INTEGER NOT NULL DEFAULT 0, series_name_order_section INTEGER NOT NULL DEFAULT 0, album_pid INTEGER NOT NULL DEFAULT 0, album_order INTEGER NOT NULL DEFAULT 0, album_order_section INTEGER NOT NULL DEFAULT 0, album_artist_pid INTEGER NOT NULL DEFAULT 0, album_artist_order INTEGER NOT NULL DEFAULT 0, album_artist_order_section INTEGER NOT NULL DEFAULT 0, composer_pid INTEGER NOT NULL DEFAULT 0, composer_order INTEGER NOT NULL DEFAULT 0, composer_order_section INTEGER NOT NULL DEFAULT 0, genre_id INTEGER NOT NULL DEFAULT 0, genre_order INTEGER NOT NULL DEFAULT 0, genre_order_section INTEGER NOT NULL DEFAULT 0, disc_number INTEGER NOT NULL DEFAULT 0, track_number INTEGER NOT NULL DEFAULT 0, episode_sort_id INTEGER NOT NULL DEFAULT 0, base_location_id INTEGER NOT NULL DEFAULT 0, remote_location_id INTEGER NOT NULL DEFAULT 0, exclude_from_shuffle INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, in_my_library INTEGER NOT NULL DEFAULT 0, is_compilation INTEGER NOT NULL DEFAULT 0, date_added INTEGER NOT NULL DEFAULT 0, show_composer INTEGER NOT NULL DEFAULT 0, is_music_show INTEGER NOT NULL DEFAULT 0, date_downloaded INTEGER NOT NULL DEFAULT 0, download_source_container_pid INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_artist (item_artist_pid INTEGER PRIMARY KEY, item_artist TEXT NOT NULL DEFAULT '', sort_item_artist TEXT, series_name TEXT NOT NULL DEFAULT '', sort_series_name TEXT, grouping_key BLOB, cloud_status INTEGER NOT NULL DEFAULT 0, store_id INTEGER NOT NULL DEFAULT 0, representative_item_pid INTEGER NOT NULL DEFAULT 0, keep_local INTEGER NOT NULL DEFAULT 0, keep_local_status INTEGER NOT NULL DEFAULT 0, keep_local_status_reason INTEGER NOT NULL DEFAULT 0, keep_local_constraints INTEGER NOT NULL DEFAULT 0, app_data BLOB, sync_id INTEGER NOT NULL DEFAULT 0, classical_experience_available INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_extra (item_pid INTEGER PRIMARY KEY, title TEXT NOT NULL DEFAULT '', sort_title TEXT, disc_count INTEGER NOT NULL DEFAULT 0, track_count INTEGER NOT NULL DEFAULT 0, total_time_ms REAL NOT NULL DEFAULT 0, year INTEGER NOT NULL DEFAULT 0, location TEXT NOT NULL DEFAULT '', file_size INTEGER NOT NULL DEFAULT 0, integrity BLOB, is_audible_audio_book INTEGER NOT NULL DEFAULT 0, date_modified INTEGER NOT NULL DEFAULT 0, media_kind INTEGER NOT NULL DEFAULT 0, content_rating INTEGER NOT NULL DEFAULT 0, content_rating_level INTEGER NOT NULL DEFAULT 0, is_user_disabled INTEGER NOT NULL DEFAULT 0, bpm INTEGER NOT NULL DEFAULT 0, genius_id INTEGER NOT NULL DEFAULT 0, comment TEXT, grouping TEXT, description TEXT, description_long TEXT, collection_description TEXT, copyright TEXT, pending_genius_checksum INTEGER NOT NULL DEFAULT 0, category_id INTEGER NOT NULL DEFAULT 0, location_kind_id INTEGER NOT NULL DEFAULT 0, version TEXT NOT NULL DEFAULT '', display_version TEXT NOT NULL DEFAULT '', classical_work TEXT NOT NULL DEFAULT '', classical_movement TEXT NOT NULL DEFAULT '', classical_movement_count INTEGER NOT NULL DEFAULT 0, classical_movement_number INTEGER NOT NULL DEFAULT 0, is_preorder INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_playback (item_pid INTEGER PRIMARY KEY, audio_format INTEGER NOT NULL DEFAULT 0, bit_rate INTEGER NOT NULL DEFAULT 0, codec_type INTEGER NOT NULL DEFAULT 0, codec_subtype INTEGER NOT NULL DEFAULT 0, data_kind INTEGER NOT NULL DEFAULT 0, data_url TEXT, duration INTEGER NOT NULL DEFAULT 0, eq_preset TEXT, format TEXT, gapless_heuristic_info INTEGER NOT NULL DEFAULT 0, gapless_encoding_delay INTEGER NOT NULL DEFAULT 0, gapless_encoding_drain INTEGER NOT NULL DEFAULT 0, gapless_last_frame_resynch INTEGER NOT NULL DEFAULT 0, has_video INTEGER NOT NULL DEFAULT 0, relative_volume INTEGER, sample_rate REAL NOT NULL DEFAULT 0, start_time_ms REAL NOT NULL DEFAULT 0, stop_time_ms REAL NOT NULL DEFAULT 0, volume_normalization_energy INTEGER NOT NULL DEFAULT 0, progression_direction INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_search (item_pid INTEGER PRIMARY KEY, search_title INTEGER NOT NULL DEFAULT 0, search_album INTEGER NOT NULL DEFAULT 0, search_artist INTEGER NOT NULL DEFAULT 0, search_composer INTEGER NOT NULL DEFAULT 0, search_album_artist INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_state (item_pid INTEGER PRIMARY KEY, database_id TEXT, persistent_id INTEGER NOT NULL, contained_persistent_id INTEGER DEFAULT 0, sync_id INTEGER DEFAULT 0, person_id TEXT, cloud_id INTEGER DEFAULT 0, cloud_album_id TEXT, cloud_artist_id TEXT, recommendation_id TEXT, store_playlist_id TEXT, adam_id INTEGER DEFAULT 0, universal_cloud_library_id TEXT, purchased_adam_id INTEGER DEFAULT 0, subscription_adam_id INTEGER DEFAULT 0, social_profile_id TEXT, reporting_adam_id INTEGER DEFAULT 0, asset_adam_id INTEGER DEFAULT 0, lyrics_adam_id INTEGER DEFAULT 0, radio_station_string_id TEXT, radio_station_hash TEXT, radio_station_id INTEGER DEFAULT 0, radio_station_event_id TEXT, container_unique_id TEXT, handoff_correlation_id TEXT, content_item_id TEXT, lyrics_id TEXT, exclude_from_shuffle INTEGER DEFAULT 0, is_placeholder INTEGER DEFAULT 0, vendor_id TEXT, opaque_id TEXT, version_hash TEXT, is_valid_content_type INTEGER DEFAULT 0, is_library_added INTEGER DEFAULT 0, has_explicit_content INTEGER DEFAULT 0, is_library_add_eligible INTEGER DEFAULT 0, keep_local_enable_state INTEGER DEFAULT 0, keep_local_managed_status INTEGER DEFAULT 0, keep_local_managed_status_reason INTEGER DEFAULT 0, keep_local_constraints INTEGER DEFAULT 0, has_non_purgeable_asset INTEGER DEFAULT 0, is_store_redownloadable INTEGER DEFAULT 0, media_type INTEGER DEFAULT 0, title TEXT, location TEXT, hls_asset_traits INTEGER DEFAULT 0, is_mastered_for_itunes INTEGER DEFAULT 0, match_redownload_params TEXT, purchase_history_redownload_params TEXT, playback_endpoint_type INTEGER DEFAULT 0, is_protected INTEGER NOT NULL DEFAULT 0, liked_state INTEGER NOT NULL DEFAULT 0, has_redownloadable_catalog_asset INTEGER DEFAULT 0, has_non_purgeable_subscription_protected_local_asset INTEGER DEFAULT 0, is_home_sharing_asset_available INTEGER DEFAULT 0, catalog_asset_requires_subscription INTEGER DEFAULT 0, catalog_asset_requires_user_upload INTEGER DEFAULT 0, contains_downloaded_or_purchased_content INTEGER DEFAULT 0, has_only_explicit_content INTEGER DEFAULT 0, has_only_explicit_downloaded_content INTEGER DEFAULT 0, playable_category INTEGER DEFAULT 0, playable_item_kind INTEGER DEFAULT 0, is_supported_type INTEGER DEFAULT 1, is_library_added_container INTEGER DEFAULT 0);"
        "CREATE TABLE item_stats (item_pid INTEGER PRIMARY KEY, user_rating INTEGER NOT NULL DEFAULT 0, needs_restore INTEGER NOT NULL DEFAULT 0, download_identifier TEXT, play_count_user INTEGER NOT NULL DEFAULT 0, play_count_recent INTEGER NOT NULL DEFAULT 0, has_been_played INTEGER NOT NULL DEFAULT 0, date_played INTEGER NOT NULL DEFAULT 0, date_skipped INTEGER NOT NULL DEFAULT 0, date_accessed INTEGER NOT NULL DEFAULT 0, is_alarm INTEGER NOT NULL DEFAULT 0, skip_count_user INTEGER NOT NULL DEFAULT 0, skip_count_recent INTEGER NOT NULL DEFAULT 0, remember_bookmark INTEGER NOT NULL DEFAULT 0, bookmark_time_ms REAL NOT NULL DEFAULT 0, hidden INTEGER NOT NULL DEFAULT 0, chosen_by_auto_fill INTEGER NOT NULL DEFAULT 0, liked_state INTEGER NOT NULL DEFAULT 0, liked_state_changed INTEGER NOT NULL DEFAULT 0, user_rating_is_derived INTEGER NOT NULL DEFAULT 0, liked_state_changed_date INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_store (item_pid INTEGER PRIMARY KEY, store_item_id INTEGER NOT NULL DEFAULT 0, store_composer_id INTEGER NOT NULL DEFAULT 0, store_genre_id INTEGER NOT NULL DEFAULT 0, store_playlist_id INTEGER NOT NULL DEFAULT 0, storefront_id INTEGER NOT NULL DEFAULT 0, purchase_history_id INTEGER NOT NULL DEFAULT 0, purchase_history_token INTEGER NOT NULL DEFAULT 0, purchase_history_redownload_params TEXT, store_saga_id INTEGER NOT NULL DEFAULT 0, match_redownload_params TEXT, cloud_status INTEGER NOT NULL DEFAULT 0, sync_id INTEGER NOT NULL DEFAULT 0, home_sharing_id INTEGER NOT NULL DEFAULT 0, is_ota_purchased INTEGER NOT NULL DEFAULT 0, store_kind INTEGER NOT NULL DEFAULT 0, account_id INTEGER NOT NULL DEFAULT 0, downloader_account_id INTEGER NOT NULL DEFAULT 0, family_account_id INTEGER NOT NULL DEFAULT 0, is_protected INTEGER NOT NULL DEFAULT 0, key_versions INTEGER NOT NULL DEFAULT 0, key_platform_id INTEGER NOT NULL DEFAULT 0, key_id INTEGER NOT NULL DEFAULT 0, key_id_2 INTEGER NOT NULL DEFAULT 0, date_purchased INTEGER NOT NULL DEFAULT 0, date_released INTEGER NOT NULL DEFAULT 0, external_guid TEXT, feed_url TEXT, artwork_url TEXT, store_xid TEXT, store_flavor TEXT, store_matched_status INTEGER NOT NULL DEFAULT 0, store_redownloaded_status INTEGER NOT NULL DEFAULT 0, extras_url TEXT NOT NULL DEFAULT '', vpp_is_licensed INTEGER NOT NULL DEFAULT 0, vpp_org_id INTEGER NOT NULL DEFAULT 0, vpp_org_name TEXT NOT NULL DEFAULT '', sync_redownload_params TEXT NOT NULL DEFAULT '', needs_reporting INTEGER NOT NULL DEFAULT 0, subscription_store_item_id INTEGER NOT NULL DEFAULT 0, playback_endpoint_type INTEGER NOT NULL DEFAULT 0, is_mastered_for_itunes INTEGER NOT NULL DEFAULT 0, radio_station_id TEXT NOT NULL DEFAULT '', advertisement_unique_id TEXT NOT NULL DEFAULT '', advertisement_type INTEGER NOT NULL DEFAULT 0, is_artist_uploaded_content INTEGER NOT NULL DEFAULT 0, cloud_asset_available INTEGER NOT NULL DEFAULT 0, is_subscription INTEGER NOT NULL DEFAULT 0, sync_in_my_library INTEGER NOT NULL DEFAULT 0, cloud_in_my_library INTEGER NOT NULL DEFAULT 0, cloud_album_id TEXT NOT NULL DEFAULT '', cloud_playback_endpoint_type INTEGER NOT NULL DEFAULT 0, cloud_universal_library_id TEXT NOT NULL DEFAULT '', reporting_store_item_id INTEGER NOT NULL DEFAULT 0, asset_store_item_id INTEGER NOT NULL DEFAULT 0, extended_playback_attribute INTEGER NOT NULL DEFAULT 0, extended_lyrics_attribute INTEGER NOT NULL DEFAULT 0, store_canonical_id TEXT NOT NULL DEFAULT '', tv_show_canonical_id TEXT NOT NULL DEFAULT '', tv_season_canonical_id TEXT NOT NULL DEFAULT '', immersive_deep_link_url TEXT NOT NULL DEFAULT '', expected_release_date INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE item_video (item_pid INTEGER PRIMARY KEY, video_quality INTEGER NOT NULL DEFAULT 0, is_rental INTEGER NOT NULL DEFAULT 0, has_chapter_data INTEGER NOT NULL DEFAULT 0, season_number INTEGER NOT NULL DEFAULT 0, episode_id TEXT NOT NULL DEFAULT '', network_name TEXT NOT NULL DEFAULT '', extended_content_rating TEXT NOT NULL DEFAULT '', movie_info TEXT NOT NULL DEFAULT '', has_alternate_audio INTEGER NOT NULL DEFAULT 0, has_subtitles INTEGER NOT NULL DEFAULT 0, audio_language INTEGER NOT NULL DEFAULT 0, audio_track_index INTEGER NOT NULL DEFAULT 0, audio_track_id INTEGER NOT NULL DEFAULT 0, subtitle_language INTEGER NOT NULL DEFAULT 0, subtitle_track_index INTEGER NOT NULL DEFAULT 0, rental_duration INTEGER NOT NULL DEFAULT 0, rental_playback_duration INTEGER NOT NULL DEFAULT 0, rental_playback_date_started INTEGER NOT NULL DEFAULT 0, rental_date_started INTEGER NOT NULL DEFAULT 0, is_demo INTEGER NOT NULL DEFAULT 0, has_hls INTEGER NOT NULL DEFAULT 0, audio_track_locale TEXT NOT NULL DEFAULT '', show_sort_type INTEGER NOT NULL DEFAULT 0, episode_type INTEGER NOT NULL DEFAULT 0, episode_type_display_name TEXT NOT NULL DEFAULT '', episode_sub_sort_order INTEGER NOT NULL DEFAULT 0, hls_offline_playback_keys BLOB, is_premium INTEGER NOT NULL DEFAULT 0, color_capability INTEGER NOT NULL DEFAULT 0, hls_color_capability INTEGER NOT NULL DEFAULT 0, hls_video_quality INTEGER NOT NULL DEFAULT 0, hls_playlist_url TEXT NOT NULL DEFAULT '', audio_capability INTEGER NOT NULL DEFAULT 0, hls_audio_capability INTEGER NOT NULL DEFAULT 0, hls_asset_traits INTEGER NOT NULL DEFAULT 0, hls_key_server_url TEXT NOT NULL DEFAULT '', hls_key_cert_url TEXT NOT NULL DEFAULT '', hls_key_server_protocol TEXT NOT NULL DEFAULT '');"
        "CREATE TABLE lyrics (item_pid INTEGER PRIMARY KEY, checksum INTEGER NOT NULL DEFAULT 0, pending_checksum INTEGER NOT NULL DEFAULT 0, lyrics TEXT NOT NULL DEFAULT '', store_lyrics_available INTEGER NOT NULL DEFAULT 0, time_synced_lyrics_available INTEGER NOT NULL DEFAULT 0, downloaded_catalog_lyrics_available INTEGER NOT NULL DEFAULT 0);"
        "CREATE TABLE \"sort_map\" (name TEXT NOT NULL UNIQUE, name_order INTEGER UNIQUE, name_section INTEGER, sort_key BLOB NOT NULL DEFAULT x'');"
        "CREATE INDEX idx_item_album ON item (album_pid);"
        "CREATE INDEX idx_item_extra_location ON item_extra (location);";
    ExecSQLOrDie(db, ddlSQL);

    if (withInsertTriggers) {
        // Reproduces real-device failure + 0.1.5 sync triggers:
        // 1. item INSERT creates default item_state + entity_revision
        // 2. item_store INSERT overwrites item_state.is_library_added=0 (and state flags/title/loc)
        //    and overwrites item.in_my_library=0, remote_location_id=0
        // 3. item UPDATE sync trigger corrupts item_state unless item_state fixup runs LAST
        const char *trigSQL =
            "CREATE TRIGGER update_item_state_on_insert AFTER INSERT ON item BEGIN "
            "  INSERT INTO item_state (item_pid, persistent_id, media_type, is_protected, is_library_added) "
            "    VALUES (NEW.item_pid, NEW.item_pid, NEW.media_type, 1, 0);"
            "  INSERT OR IGNORE INTO entity_revision (entity_pid, deleted, class, revision_type) "
            "    VALUES (NEW.item_pid, 0, 1, 0);"
            "END;"
            "CREATE TRIGGER item_state_store_insert_sync AFTER INSERT ON item_store BEGIN "
            "  UPDATE item_state SET is_library_added = 0, is_protected = 1, title = '', location = '', "
            "    is_placeholder = 1, contains_downloaded_or_purchased_content = 0, "
            "    has_non_purgeable_asset = 0, is_supported_type = 0, "
            "    catalog_asset_requires_subscription = 1, has_redownloadable_catalog_asset = 1 "
            "  WHERE item_pid = NEW.item_pid;"
            "END;"
            "CREATE TRIGGER on_insert_item_setInMyLibraryColumn AFTER INSERT ON item_store BEGIN "
            "  UPDATE item SET in_my_library = 0, remote_location_id = 0, base_location_id = 0 "
            "  WHERE item_pid = NEW.item_pid;"
            "END;"
            "CREATE TRIGGER item_state_update_sync AFTER UPDATE ON item BEGIN "
            "  UPDATE item_state SET is_library_added = 0, title = 'stale-from-item-update' "
            "  WHERE item_pid = NEW.item_pid;"
            "END;";
        ExecSQLOrDie(db, trigSQL);
    }

    const char *seedSQL =
        "INSERT INTO _MLDatabaseProperties VALUES ('MLDatabaseVersion', 'SECRET-PROPERTY-TOKEN-XYZ');"
        "INSERT INTO _MLDatabaseProperties VALUES ('MLDatabaseUID', '1234567890ABCDEF');"
        "INSERT INTO base_location VALUES (0, '');"
        "INSERT INTO base_location VALUES (200, 'Music/Cache');"
        "INSERT INTO base_location VALUES (250, 'Music/Downloads');"
        "INSERT INTO item_artist VALUES (33676873, 'Existing Artist', 'Existing Artist', '', NULL, X'0102', 0, 1201588266, 3040241, 0, 0, 0, 0, NULL, 0, 0);"
        "INSERT INTO album_artist VALUES (119631312, 'Existing Artist', 'Existing Artist', X'0102', 0, 1201588266, 3040241, 0, 0, 0, 0, NULL, 0, '', 0, 0, 0, 3066606649344, 7, 1);"
        "INSERT INTO album VALUES (67188080, 'Existing Album', 'Existing Album', 119631312, 3040241, X'0304', 0, 0, 0, 0, NULL, 0, 1998, 0, 0, 0, 0, NULL, 0, 0, 0, 0, 0, 1440649306, 'l.TuST4wx', 0, 'Existing Editorial Note', -87494400, 0, 0, 1, 0, 0, '', 0);"
        "INSERT INTO composer VALUES (89078711, 'Template Composer', 'Template Composer', X'06', 0, 3040241, 0, 0, 0, 0, 0);"
        "INSERT INTO genre VALUES (53391737, 'Electronic', X'07', 0, 3040241, 0, 0, 0, 0, 0);"
        "INSERT INTO entity_revision (entity_pid, deleted, class, revision_type) VALUES (33676873, 0, 2, 0);"
        "INSERT INTO entity_revision (entity_pid, deleted, class, revision_type) VALUES (119631312, 0, 3, 0);"
        "INSERT INTO entity_revision (entity_pid, deleted, class, revision_type) VALUES (67188080, 0, 4, 0);"
        "INSERT INTO sort_map VALUES ('Existing Key', 523986010112, 0, X'AA');"
        "INSERT INTO container VALUES (10, 0, 800970000, 800970000, 0, 'Library', 0, 1, 0, 0, 8, 0, 0, 0, NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, NULL, 0, 0, 0, 0, 0, 0, '', 0, 0, 0, 0, 0, 0, 0, 0, '', '', 0, 0, 0, 0, 0, '', '', 0, 0, 0, 0, 0, 0, 0, 0, 0, '', '', '', 0, 0, 0, '', 0, '', '', 0, 0, 0, '', 0, 0, 0, 0, 0, '', '', 0, 0, 0, '');"
        "INSERT INTO container_item VALUES (11, 10, 3040241, 0, 'UUID-1', 'PUUID-1', 'OCC-1');"
        "INSERT INTO artwork VALUES ('tok-1', 1, 'Artwork/Originals/AA/tok-1.jpg', 1, NULL, 0);"
        "INSERT INTO artwork_token VALUES (3040241, 'tok-1', 1, 1, 1, 0, '', '', '', '', '', '', '', -1, -1);"
        "INSERT INTO best_artwork_token VALUES (3040241, 1, 1, 'tok-1', '', 0, 0);"
        "INSERT INTO artwork_token VALUES (67188080, 'tok-1', 1, 1, 4, 0, '', '', '', '', '', '', '', -1, -1);"
        "INSERT INTO best_artwork_token VALUES (67188080, 4, 1, 'tok-1', '', 0, 0);"
        "INSERT INTO item_state (item_pid, persistent_id, title, is_protected, is_library_added) VALUES (9999999, 9999999, 'Orphan State', 1, 0);";
    ExecSQLOrDie(db, seedSQL);

    if (includeBrokenTriggerTable) {
        ExecSQLOrDie(db,
            "CREATE TABLE broken_search (item_pid INTEGER PRIMARY KEY, title TEXT);"
            "INSERT INTO broken_search VALUES (3040241, 'Seed Track');"
            "CREATE TRIGGER fail_broken_search BEFORE INSERT ON broken_search BEGIN "
            "  SELECT RAISE(ABORT, 'simulated FTS tokenizer failure'); "
            "END;");
    }

    sqlite3_close(db);
}

static NSString *CreateDummyFile(NSString *path, const char *content) {
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSString stringWithUTF8String:content] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    return path;
}

static NSString *ReadTextFile(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path options:0 error:NULL];
    if (!d) return @"";
    return [[NSString alloc] initWithBytes:d.bytes length:d.length encoding:NSUTF8StringEncoding] ?: @"";
}

static void test_device_ddl_counts_and_triggers_indexes_props(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t1");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "DO_NOT_LEAK_UNLESS_CHOSEN", "0000-unselected.mp3", "MP3", 778924083, 256, 0, 0, 0, 1, 1, 8);
    SeedRealDeviceItem(db, 3040242, "ユキくんあのね", "912c5abb-4fe1-4c05-ab28-54826dc13c52.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    TEST_ASSERT(TableColumnCount(dbPath, "item") == 38, "item 38 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_extra") == 34, "item_extra 34 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_playback") == 21, "item_playback 21 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_search") == 6, "item_search 6 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_state") == 64, "item_state 64 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_stats") == 21, "item_stats 21 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_store") == 62, "item_store 62 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_video") == 39, "item_video 39 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "album") == 35, "album 35 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "album_artist") == 20, "album_artist 20 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "item_artist") == 16, "item_artist 16 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "composer") == 11, "composer 11 cols");
    TEST_ASSERT(TableColumnCount(dbPath, "genre") == 10, "genre 10 cols");

    NSString *logPath = [tmp stringByAppendingPathComponent:@"reach.log"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:logPath];
    NSString *schemaPath = [tmp stringByAppendingPathComponent:@"schema.txt"];
    NSError *err = nil;
    TEST_ASSERT([MIDBCore dumpSchemaFromDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro-d"] outputFilePath:schemaPath logger:logger error:&err], "schema dump ok");

    NSString *movpkgDir = [mediaDir stringByAppendingPathComponent:@"Music/Cache/912c5abb-4fe1-4c05-ab28-54826dc13c52.movpkg"];
    [[NSFileManager defaultManager] createDirectoryAtPath:movpkgDir withIntermediateDirectories:YES attributes:nil error:NULL];
    MITemplateResolution *tmpl = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath
                                                                tempCopyDir:[tmp stringByAppendingPathComponent:@"ro-t"]
                                                                  mediaRoot:mediaDir
                                                                 grantBlock:nil
                                                                     logger:logger
                                                                      error:&err];
    TEST_ASSERT(tmpl != nil && tmpl.templateItemPID == 3040242, "selected base_location_id=200 over 0");

    NSString *schemaText = ReadTextFile(schemaPath);
    NSString *logText = ReadTextFile(logPath);

    TEST_ASSERT([schemaText rangeOfString:@"== INDEXES"].location != NSNotFound, "schema dump has INDEXES");
    TEST_ASSERT([schemaText rangeOfString:@"idx_item_extra_location"].location != NSNotFound, "index sql present");
    TEST_ASSERT([schemaText rangeOfString:@"== TRIGGERS"].location != NSNotFound, "schema dump has TRIGGERS");
    TEST_ASSERT([schemaText rangeOfString:@"update_item_state_on_insert"].location != NSNotFound, "trigger sql present");
    TEST_ASSERT([schemaText rangeOfString:@"== _MLDatabaseProperties KEYS"].location != NSNotFound, "schema dump has MLDBProps keys");
    TEST_ASSERT([schemaText rangeOfString:@"MLDatabaseVersion (valueLen=25)"].location != NSNotFound, "MLDBProps value length recorded");
    TEST_ASSERT([schemaText rangeOfString:@"SECRET-PROPERTY-TOKEN-XYZ"].location == NSNotFound, "MLDBProps secret value NOT leaked in schema dump");

    TEST_ASSERT([logText rangeOfString:@"[Schema][Index] idx_item_extra_location"].location != NSNotFound, "reach log has index");
    TEST_ASSERT([logText rangeOfString:@"[Schema][Trigger] update_item_state_on_insert"].location != NSNotFound, "reach log has trigger");
    TEST_ASSERT([logText rangeOfString:@"[Schema][MLProp] MLDatabaseVersion (valueLen=25)"].location != NSNotFound, "reach log has prop len");
    TEST_ASSERT([logText rangeOfString:@"SECRET-PROPERTY-TOKEN-XYZ"].location == NSNotFound, "MLDBProps secret value NOT leaked in reach log");
    TEST_ASSERT([logText rangeOfString:@"[Template][Summary]"].location != NSNotFound, "reach log has aggregate summary");
    TEST_ASSERT([logText rangeOfString:@"byBaseLocation={"].location != NSNotFound, "summary has byBaseLocation");
    TEST_ASSERT([logText rangeOfString:@"byExtension={"].location != NSNotFound, "summary has byExtension");
    TEST_ASSERT([logText rangeOfString:@"DO_NOT_LEAK_UNLESS_CHOSEN"].location == NSNotFound, "non-chosen track title NOT leaked");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_device_ddl_counts_and_triggers_indexes_props");
}

static void test_movpkg_dir_trigger_upsert_mp3_codec_and_pid_range(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t2");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    // Exact device template values from BRIEF-0.1.4.md / device log
    SeedRealDeviceItem(db, 3040241, "ユキくんあのね", "912c5abb-4fe1-4c05-ab28-54826dc13c52.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    // Seed .movpkg as a DIRECTORY package under Media/Music/Cache/ (mode 0700)
    NSString *movpkgDir = [mediaDir stringByAppendingPathComponent:@"Music/Cache/912c5abb-4fe1-4c05-ab28-54826dc13c52.movpkg"];
    [[NSFileManager defaultManager] createDirectoryAtPath:movpkgDir withIntermediateDirectories:YES attributes:nil error:NULL];
    CreateDummyFile([movpkgDir stringByAppendingPathComponent:@"boot.xml"], "<xml/>");
    NSString *srcMP3 = CreateDummyFile([tmp stringByAppendingPathComponent:@"darling.mp3"], "FAKE-MP3-PAYLOAD-DATA-2026");

    NSString *logPath = [tmp stringByAppendingPathComponent:@"import.log"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:logPath];

    NSError *err = nil;
    MITemplateResolution *tmpl = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath
                                                                tempCopyDir:[tmp stringByAppendingPathComponent:@"ro-tmpl"]
                                                                  mediaRoot:mediaDir
                                                                 grantBlock:nil
                                                                     logger:logger
                                                                      error:&err];
    TEST_ASSERT(tmpl != nil, err.localizedDescription.UTF8String);
    TEST_ASSERT(tmpl.templateItemPID == 3040241, "picked .movpkg template");
    TEST_ASSERT(!tmpl.usedFallback, "accepted .movpkg directory without F00 fallback");
    NSString *expectedCacheDir = [mediaDir stringByAppendingPathComponent:@"Music/Cache"];
    TEST_ASSERT([tmpl.destinationDirectory isEqualToString:expectedCacheDir], "destDir is parent Media/Music/Cache");

    NSString *fn = nil, *fp = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcMP3 intoDestinationDir:tmpl.destinationDirectory createIfMissing:tmpl.usedFallback grantBlock:nil outFilename:&fn outFullPath:&fp logger:logger error:&err], "copy into Music/Cache ok");
    NSString *derivedLoc = [MIDBCore deriveLocationFromTemplate:tmpl filename:fn];
    TEST_ASSERT([derivedLoc isEqualToString:fn], "bare filename location preserved");
    TEST_ASSERT(access(fp.fileSystemRepresentation, F_OK) == 0, "new mp3 exists inside Media/Music/Cache");

    int64_t prevMaxItem = QueryInt64(dbPath, "SELECT MAX(item_pid) FROM item;");
    int64_t prevMaxAlbum = QueryInt64(dbPath, "SELECT MAX(album_pid) FROM album;");
    int64_t prevMaxArtist = QueryInt64(dbPath, "SELECT MAX(item_artist_pid) FROM item_artist;");
    int64_t prevMaxAlbArtist = QueryInt64(dbPath, "SELECT MAX(album_artist_pid) FROM album_artist;");
    int64_t prevMaxComposer = QueryInt64(dbPath, "SELECT MAX(composer_pid) FROM composer;");
    int64_t prevMaxGenre = QueryInt64(dbPath, "SELECT MAX(genre_id) FROM genre;");

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"ダーリン cover";
    meta.artist = @"New Artist 2026";
    meta.album = @"New Album 2026";
    meta.composer = @"New Composer";
    meta.genre = @"J-Pop";
    meta.durationSeconds = 148.72;
    meta.trackNumber = 1;
    meta.discNumber = 1;
    meta.fileSize = 26;
    meta.bitRateBps = 128000.0;
    meta.sampleRateHz = 44100.0;
    meta.year = 2026;

    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta
                                                 databasePath:dbPath
                                               targetLocation:derivedLoc
                                     preferredTemplateItemPID:tmpl.templateItemPID
                                         usedFallbackLocation:tmpl.usedFallback
                                        forceFailBeforeCommit:NO
                                                       logger:logger];
    TEST_ASSERT(res.succeeded, res.errorMessage.UTF8String);
    TEST_ASSERT([res.storedLocation isEqualToString:fn], "stored bare filename");
    TEST_ASSERT([res.integrityCheckResult isEqualToString:@"ok"], "integrity_check ok");

    NSString *logText = ReadTextFile(logPath);
    TEST_ASSERT([logText rangeOfString:@"[DB] triggers ("].location != NSNotFound, "import start logs triggers");
    TEST_ASSERT([logText rangeOfString:@"update_item_state_on_insert(item)"].location != NSNotFound, "import start lists trigger name");
    TEST_ASSERT([logText rangeOfString:@"[DB][TriggerSQL]"].location != NSNotFound, "import start dumps full trigger SQL");
    TEST_ASSERT([logText rangeOfString:@"CREATE TRIGGER item_state_store_insert_sync"].location != NSNotFound, "trigger SQL dump contains sync trigger SQL");
    TEST_ASSERT([logText rangeOfString:@"trigger-created row replaced: item_state"].location != NSNotFound, "item_state trigger row replaced via upsert");
    TEST_ASSERT([logText rangeOfString:@"[DB] final fixup (1/2) item: changes=1"].location != NSNotFound, "item fixup logged with changes=1");
    TEST_ASSERT([logText rangeOfString:@"[DB] final fixup (2/2) item_state: changes=1"].location != NSNotFound, "item_state fixup logged with changes=1");

    // Check PID allocation ranges: MAX(pk) + 1 .. MAX(pk) + 100001
    TEST_ASSERT(res.itemPID >= prevMaxItem + 1 && res.itemPID <= prevMaxItem + 100001, "item_pid in MAX+1..MAX+100001 range");
    int64_t newAlb = QueryInt64(dbPath, "SELECT album_pid FROM album WHERE album = 'New Album 2026';");
    int64_t newArt = QueryInt64(dbPath, "SELECT item_artist_pid FROM item_artist WHERE item_artist = 'New Artist 2026';");
    int64_t newAlbArt = QueryInt64(dbPath, "SELECT album_artist_pid FROM album_artist WHERE album_artist = 'New Artist 2026';");
    int64_t newComp = QueryInt64(dbPath, "SELECT composer_pid FROM composer WHERE composer = 'New Composer';");
    int64_t newGenre = QueryInt64(dbPath, "SELECT genre_id FROM genre WHERE genre = 'J-Pop';");
    TEST_ASSERT(newAlb >= prevMaxAlbum + 1 && newAlb <= prevMaxAlbum + 100001, "album_pid in MAX+1..MAX+100001");
    TEST_ASSERT(newArt >= prevMaxArtist + 1 && newArt <= prevMaxArtist + 100001, "item_artist_pid in MAX+1..MAX+100001");
    TEST_ASSERT(newAlbArt >= prevMaxAlbArtist + 1 && newAlbArt <= prevMaxAlbArtist + 100001, "album_artist_pid in MAX+1..MAX+100001");
    TEST_ASSERT(newComp >= prevMaxComposer + 1 && newComp <= prevMaxComposer + 100001, "composer_pid in MAX+1..MAX+100001");
    TEST_ASSERT(newGenre >= prevMaxGenre + 1 && newGenre <= prevMaxGenre + 100001, "genre_id in MAX+1..MAX+100001");

    // Check item base/remote location/in_my_library restored after sync triggers, item_extra media/location kind, playback mp3 codec
    char sql[256];
    snprintf(sql, sizeof(sql), "SELECT in_my_library FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "in_my_library=1 restored after item_store sync trigger");
    snprintf(sql, sizeof(sql), "SELECT base_location_id FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 200, "base_location_id=200 kept from Cache template after sync trigger");
    snprintf(sql, sizeof(sql), "SELECT remote_location_id FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 200, "remote_location_id=200 restored after sync trigger");
    snprintf(sql, sizeof(sql), "SELECT media_kind FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "item_extra.media_kind=1 cloned");
    snprintf(sql, sizeof(sql), "SELECT location_kind_id FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 12, "item_extra.location_kind_id=12 cloned");
    snprintf(sql, sizeof(sql), "SELECT codec_type FROM item_playback WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 778924083LL, "codec_type = '.mp3' (778924083)");
    snprintf(sql, sizeof(sql), "SELECT codec_subtype FROM item_playback WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "codec_subtype = 0");
    snprintf(sql, sizeof(sql), "SELECT format FROM item_playback WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:@"MP3"], "format = MP3");
    snprintf(sql, sizeof(sql), "SELECT audio_format FROM item_playback WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 256, "audio_format=256 cloned");

    // Check item_state fixup restored all required columns after item/item_store sync triggers
    snprintf(sql, sizeof(sql), "SELECT persistent_id FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == res.itemPID, "persistent_id = newItemPID after upsert");
    snprintf(sql, sizeof(sql), "SELECT title FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:@"ダーリン cover"], "item_state.title restored after sync/update triggers");
    snprintf(sql, sizeof(sql), "SELECT is_protected FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_state.is_protected replaced with 0");
    snprintf(sql, sizeof(sql), "SELECT is_library_added FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "item_state.is_library_added restored to 1 after sync triggers");
    snprintf(sql, sizeof(sql), "SELECT is_placeholder FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_state.is_placeholder restored to 0");
    snprintf(sql, sizeof(sql), "SELECT contains_downloaded_or_purchased_content FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "item_state.contains_downloaded_or_purchased_content restored to 1");
    snprintf(sql, sizeof(sql), "SELECT has_non_purgeable_asset FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "item_state.has_non_purgeable_asset restored to 1");
    snprintf(sql, sizeof(sql), "SELECT is_supported_type FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "item_state.is_supported_type restored to 1");
    snprintf(sql, sizeof(sql), "SELECT catalog_asset_requires_subscription FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_state.catalog_asset_requires_subscription restored to 0");
    snprintf(sql, sizeof(sql), "SELECT has_redownloadable_catalog_asset FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_state.has_redownloadable_catalog_asset restored to 0");
    snprintf(sql, sizeof(sql), "SELECT location FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:derivedLoc], "item_state.location replaced cleanly");
    snprintf(sql, sizeof(sql), "SELECT match_redownload_params FROM item_state WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryIsNull(dbPath, sql), "item_state.match_redownload_params nulled");
    snprintf(sql, sizeof(sql), "SELECT integrity FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryIsNull(dbPath, sql), "item_extra.integrity nulled");
    snprintf(sql, sizeof(sql), "SELECT copyright FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryIsNull(dbPath, sql), "item_extra.copyright cleared to NULL");
    snprintf(sql, sizeof(sql), "SELECT data_url FROM item_playback WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryIsNull(dbPath, sql), "item_playback.data_url nulled");
    snprintf(sql, sizeof(sql), "SELECT cloud_status FROM item_store WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_store.cloud_status cleared");
    snprintf(sql, sizeof(sql), "SELECT is_subscription FROM item_store WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_store.is_subscription cleared");
    snprintf(sql, sizeof(sql), "SELECT download_identifier FROM item_stats WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryIsNull(dbPath, sql), "item_stats.download_identifier nulled");
    snprintf(sql, sizeof(sql), "SELECT search_title FROM item_search WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 101, "item_search integer preserved");
    snprintf(sql, sizeof(sql), "SELECT chapter_data FROM chapter WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryIsNull(dbPath, sql), "chapter.chapter_data nulled");
    snprintf(sql, sizeof(sql), "SELECT lyrics FROM lyrics WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:@""], "lyrics cleared");
    TEST_ASSERT([QueryText(dbPath, "SELECT editorial_notes FROM album WHERE album = 'New Album 2026';") isEqualToString:@""], "album editorial_notes cleared");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_movpkg_dir_trigger_upsert_mp3_codec_and_pid_range");
}

static void test_m4a_and_aac_import_extension_location_and_codec(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-m4a");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template Cache Song", "912c5abb-4fe1-4c05-ab28-54826dc13c52.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    NSString *movpkgDir = [mediaDir stringByAppendingPathComponent:@"Music/Cache/912c5abb-4fe1-4c05-ab28-54826dc13c52.movpkg"];
    [[NSFileManager defaultManager] createDirectoryAtPath:movpkgDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *srcM4A = CreateDummyFile([tmp stringByAppendingPathComponent:@"voice_memo_sample.M4A"], "FAKE-M4A-FTYP-PAYLOAD-2026");
    NSString *srcAAC = CreateDummyFile([tmp stringByAppendingPathComponent:@"raw_stream.aac"], "FAKE-AAC-ADTS-PAYLOAD-2026");

    NSString *logPath = [tmp stringByAppendingPathComponent:@"m4a-import.log"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:logPath];

    NSError *err = nil;
    MITemplateResolution *tmpl = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath
                                                                tempCopyDir:[tmp stringByAppendingPathComponent:@"ro-m4a"]
                                                                  mediaRoot:mediaDir
                                                                 grantBlock:nil
                                                                     logger:logger
                                                                      error:&err];
    TEST_ASSERT(tmpl != nil && !tmpl.usedFallback, "template resolved without fallback for m4a test");

    // 1. Import .M4A -> destination filename must keep lowercase .m4a extension
    NSString *m4aName = nil, *m4aPath = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcM4A
                                     intoDestinationDir:tmpl.destinationDirectory
                                        createIfMissing:tmpl.usedFallback
                                             grantBlock:nil
                                            outFilename:&m4aName
                                            outFullPath:&m4aPath
                                                 logger:logger
                                                  error:&err], "m4a copy succeeded");
    TEST_ASSERT([m4aName.pathExtension isEqualToString:@"m4a"], "destination filename preserves .m4a extension");
    TEST_ASSERT([m4aPath.pathExtension isEqualToString:@"m4a"], "full path preserves .m4a extension");
    TEST_ASSERT(access(m4aPath.fileSystemRepresentation, F_OK) == 0, "copied .m4a exists on disk");

    NSString *m4aLoc = [MIDBCore deriveLocationFromTemplate:tmpl filename:m4aName];
    TEST_ASSERT([m4aLoc isEqualToString:m4aName] && [m4aLoc hasSuffix:@".m4a"], "derived location keeps .m4a");

    MITrackMetadata *m4aMeta = [[MITrackMetadata alloc] init];
    m4aMeta.title = @"M4A Test Track";
    m4aMeta.artist = @"M4A Artist";
    m4aMeta.album = @"M4A Album";
    m4aMeta.durationSeconds = 95.5;
    m4aMeta.fileSize = 26;
    m4aMeta.bitRateBps = 256000.0;
    m4aMeta.sampleRateHz = 48000.0;
    m4aMeta.sourcePath = srcM4A;

    MIDBInsertResult *m4aRes = [MIDBCore insertTrackWithMetadata:m4aMeta
                                                    databasePath:dbPath
                                                  targetLocation:m4aLoc
                                        preferredTemplateItemPID:tmpl.templateItemPID
                                            usedFallbackLocation:tmpl.usedFallback
                                           forceFailBeforeCommit:NO
                                                          logger:logger];
    TEST_ASSERT(m4aRes.succeeded, m4aRes.errorMessage.UTF8String);
    TEST_ASSERT([m4aRes.storedLocation isEqualToString:m4aLoc], "item_extra.location stored .m4a location");

    char sql[256];
    snprintf(sql, sizeof(sql), "SELECT location FROM item_extra WHERE item_pid = %lld;", (long long)m4aRes.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:m4aName] && [QueryText(dbPath, sql) hasSuffix:@".m4a"], "DB item_extra.location has .m4a extension");
    snprintf(sql, sizeof(sql), "SELECT location FROM item_state WHERE item_pid = %lld;", (long long)m4aRes.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:m4aName], "DB item_state.location has .m4a extension");
    snprintf(sql, sizeof(sql), "SELECT format FROM item_playback WHERE item_pid = %lld;", (long long)m4aRes.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:@"m4a"], "item_playback.format = m4a");
    snprintf(sql, sizeof(sql), "SELECT codec_type FROM item_playback WHERE item_pid = %lld;", (long long)m4aRes.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1836069985LL, "item_playback.codec_type = 'mp4a' (1836069985)");
    snprintf(sql, sizeof(sql), "SELECT codec_subtype FROM item_playback WHERE item_pid = %lld;", (long long)m4aRes.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_playback.codec_subtype = 0");
    snprintf(sql, sizeof(sql), "SELECT audio_format FROM item_playback WHERE item_pid = %lld;", (long long)m4aRes.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 256, "item_playback.audio_format cloned");

    // 2. Import .aac -> preserves .aac filename/location and maps format="m4a", codec_type='mp4a' (1836069985)
    NSString *aacName = nil, *aacPath = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcAAC
                                     intoDestinationDir:tmpl.destinationDirectory
                                        createIfMissing:tmpl.usedFallback
                                             grantBlock:nil
                                            outFilename:&aacName
                                            outFullPath:&aacPath
                                                 logger:logger
                                                  error:&err], "aac copy succeeded");
    TEST_ASSERT([aacName.pathExtension isEqualToString:@"aac"], "destination filename preserves .aac extension");
    NSString *aacLoc = [MIDBCore deriveLocationFromTemplate:tmpl filename:aacName];
    TEST_ASSERT([aacLoc hasSuffix:@".aac"], "derived location keeps .aac");

    MITrackMetadata *aacMeta = [[MITrackMetadata alloc] init];
    aacMeta.title = @"AAC Test Track";
    aacMeta.artist = @"M4A Artist";
    aacMeta.album = @"M4A Album";
    aacMeta.durationSeconds = 60.0;
    aacMeta.fileSize = 26;
    aacMeta.bitRateBps = 192000.0;
    aacMeta.sampleRateHz = 44100.0;
    aacMeta.sourcePath = srcAAC;

    MIDBInsertResult *aacRes = [MIDBCore insertTrackWithMetadata:aacMeta
                                                    databasePath:dbPath
                                                  targetLocation:aacLoc
                                        preferredTemplateItemPID:tmpl.templateItemPID
                                            usedFallbackLocation:tmpl.usedFallback
                                           forceFailBeforeCommit:NO
                                                          logger:logger];
    TEST_ASSERT(aacRes.succeeded, aacRes.errorMessage.UTF8String);
    snprintf(sql, sizeof(sql), "SELECT location FROM item_extra WHERE item_pid = %lld;", (long long)aacRes.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:aacName], "DB item_extra.location has .aac extension");
    snprintf(sql, sizeof(sql), "SELECT format FROM item_playback WHERE item_pid = %lld;", (long long)aacRes.itemPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:@"m4a"], "aac uses item_playback.format = m4a");
    snprintf(sql, sizeof(sql), "SELECT codec_type FROM item_playback WHERE item_pid = %lld;", (long long)aacRes.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1836069985LL, "aac uses item_playback.codec_type = 'mp4a' (1836069985)");
    snprintf(sql, sizeof(sql), "SELECT codec_subtype FROM item_playback WHERE item_pid = %lld;", (long long)aacRes.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "aac uses item_playback.codec_subtype = 0");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_m4a_and_aac_import_extension_location_and_codec");
}

static void test_pid_allocation_avoids_entity_revision_collision(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t3");
    NSString *dbPath = [tmp stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    BuildDeviceDDLFixture(dbPath, NO, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template Song", "ABCD1234.mp3", "MP3", 778924083, 256, 128, 250, 200, 0, 0, 0);
    // Block all candidate PIDs in [3040242 .. 3140242] via entity_revision tombstones!
    ExecSQLOrDie(db,
        "BEGIN;"
        "WITH RECURSIVE cnt(x) AS (SELECT 3040242 UNION ALL SELECT x + 1 FROM cnt WHERE x < 3140242) "
        "INSERT OR IGNORE INTO entity_revision (entity_pid, deleted, class, revision_type) "
        "SELECT x, 1, 1, 0 FROM cnt;"
        "COMMIT;");
    sqlite3_close(db);

    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t3.log"]];
    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Collision Retry Song";
    meta.artist = @"Existing Artist";
    meta.album = @"Existing Album";
    meta.durationSeconds = 60.0;
    meta.fileSize = 1000;

    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta
                                                 databasePath:dbPath
                                               targetLocation:@"RETRY001.mp3"
                                     preferredTemplateItemPID:0
                                         usedFallbackLocation:NO
                                        forceFailBeforeCommit:NO
                                                       logger:logger];
    TEST_ASSERT(res.succeeded, res.errorMessage.UTF8String);
    TEST_ASSERT(res.itemPID > 3140242, "retried past blocked entity_revision range");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_pid_allocation_avoids_entity_revision_collision");
}

static void test_template_priority_250_over_200_over_0_and_protection(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t4");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, NO, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    // 0: unprotected .mp3; 200: unprotected .movpkg; 250: protected .m4a
    SeedRealDeviceItem(db, 100, "Zero Unprot MP3", "iTunes_Control/Music/F00/Z.mp3", "MP3", 778924083, 256, 100, 0, 0, 0, 0, 0);
    SeedRealDeviceItem(db, 200, "Cache Movpkg", "CACHE001.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    SeedRealDeviceItem(db, 250, "Downloads M4A", "DL000001.m4a", "AAC", 1836069985, 256, 100, 250, 200, 1, 1, 8);
    sqlite3_close(db);

    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t4.log"]];
    NSError *err = nil;
    MITemplateResolution *t1 = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro1"] mediaRoot:mediaDir grantBlock:nil logger:logger error:&err];
    TEST_ASSERT(t1 != nil && t1.templateItemPID == 250, "base_location_id=250 wins first");

    // Delete 250 -> 200 should beat 0
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    ExecSQLOrDie(db, "DELETE FROM item WHERE item_pid = 250;");
    sqlite3_close(db);
    MITemplateResolution *t2 = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro2"] mediaRoot:mediaDir grantBlock:nil logger:logger error:&err];
    TEST_ASSERT(t2 != nil && t2.templateItemPID == 200, "base_location_id=200 beats 0 when no 250");

    // Inside same tier (0): unprotected .mp3 beats protected .m4a
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    ExecSQLOrDie(db, "DELETE FROM item WHERE item_pid = 200;");
    SeedRealDeviceItem(db, 101, "Zero Prot M4A", "iTunes_Control/Music/F00/P.m4a", "AAC", 1836069985, 256, 100, 0, 0, 1, 1, 8);
    sqlite3_close(db);
    MITemplateResolution *t3 = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro3"] mediaRoot:mediaDir grantBlock:nil logger:logger error:&err];
    TEST_ASSERT(t3 != nil && t3.templateItemPID == 100, "unprotected .mp3 beats protected .m4a within same base_location_id tier");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_template_priority_250_over_200_over_0_and_protection");
}

static void test_downloads_250_bare_and_prefixed_and_f00_fallback(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t5");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, NO, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "DL Bare Song", "ABCD1234.m4a", "AAC", 1836069985, 256, 185, 250, 200, 1, 1, 8);
    sqlite3_close(db);

    NSString *dlTmpl = [mediaDir stringByAppendingPathComponent:@"Music/Downloads/ABCD1234.m4a"];
    CreateDummyFile(dlTmpl, "DL-M4A");
    NSString *srcMP3 = CreateDummyFile([tmp stringByAppendingPathComponent:@"src.mp3"], "MP3-DATA-123");
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t5.log"]];

    NSError *err = nil;
    MITemplateResolution *t1 = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro1"] mediaRoot:mediaDir grantBlock:nil logger:logger error:&err];
    TEST_ASSERT(t1 != nil && !t1.usedFallback, "resolved bare DL file via base_location 250");
    TEST_ASSERT([t1.destinationDirectory isEqualToString:[mediaDir stringByAppendingPathComponent:@"Music/Downloads"]], "destDir Music/Downloads");

    NSString *fn1 = nil, *fp1 = nil, *fn1b = nil, *fp1b = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcMP3 intoDestinationDir:t1.destinationDirectory createIfMissing:NO grantBlock:nil outFilename:&fn1 outFullPath:&fp1 logger:logger error:&err], "copy 1 ok");
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcMP3 intoDestinationDir:t1.destinationDirectory createIfMissing:NO grantBlock:nil outFilename:&fn1b outFullPath:&fp1b logger:logger error:&err], "copy 2 ok");
    TEST_ASSERT(![fn1b isEqualToString:fn1] && access(fp1.fileSystemRepresentation, F_OK) == 0, "distinct filenames and non-overwrite");
    TEST_ASSERT([[MIDBCore deriveLocationFromTemplate:t1 filename:fn1] isEqualToString:fn1], "bare location kept bare");

    // Delete files -> verify F00 fallback triggers only when nothing resolves
    unlink(dlTmpl.fileSystemRepresentation);
    unlink(fp1.fileSystemRepresentation);
    unlink(fp1b.fileSystemRepresentation);

    MITemplateResolution *fb = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro2"] mediaRoot:mediaDir grantBlock:nil logger:logger error:&err];
    TEST_ASSERT(fb != nil && fb.usedFallback, "fallback triggered when nothing resolves");
    NSString *f00Dir = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/Music/F00"];
    TEST_ASSERT([fb.destinationDirectory isEqualToString:f00Dir], "fallback dir iTunes_Control/Music/F00");
    NSString *fn2 = nil, *fp2 = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcMP3 intoDestinationDir:fb.destinationDirectory createIfMissing:YES grantBlock:nil outFilename:&fn2 outFullPath:&fp2 logger:logger error:&err], "fallback copy ok");
    NSString *loc2 = [MIDBCore deriveLocationFromTemplate:fb filename:fn2];
    NSString *expectedF00 = [NSString stringWithFormat:@"F00/%@", fn2];
    TEST_ASSERT([loc2 isEqualToString:expectedF00], "fallback location F00/<name>.mp3");

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Fallback Song";
    meta.durationSeconds = 30.0;
    meta.fileSize = 12;
    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta databasePath:dbPath targetLocation:loc2 preferredTemplateItemPID:fb.templateItemPID usedFallbackLocation:fb.usedFallback forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(res.succeeded, "fallback DB insert ok");
    char sql[128];
    snprintf(sql, sizeof(sql), "SELECT base_location_id FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "base_location_id=0 on F00 fallback");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_downloads_250_bare_and_prefixed_and_f00_fallback");
}

static void test_album_artist_reuse_and_unknown_fallbacks(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t6");
    NSString *dbPath = [tmp stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t6.log"]];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template", "Music/Downloads/ABCD1234.m4a", "AAC", 1836069985, 256, 185, 0, 200, 1, 1, 8);
    sqlite3_close(db);

    int64_t revBefore = QueryInt64(dbPath, "SELECT COUNT(*) FROM entity_revision;");

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Reused Track";
    meta.artist = @"Existing Artist";
    meta.album = @"Existing Album";
    meta.durationSeconds = 90.0;
    meta.fileSize = 5000;

    MIDBInsertResult *r1 = [MIDBCore insertTrackWithMetadata:meta databasePath:dbPath targetLocation:@"Music/Downloads/REUSE001.mp3" preferredTemplateItemPID:0 usedFallbackLocation:NO forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(r1.succeeded && r1.albumReused && r1.artistReused, "reused album & artist");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM album;") == 1, "no duplicate album");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM entity_revision;") == (revBefore + 1), "only item entity_revision cloned");

    MITrackMetadata *unk = [[MITrackMetadata alloc] init];
    unk.title = @"Unknown Meta";
    unk.durationSeconds = 30.0;
    unk.fileSize = 1000;
    MIDBInsertResult *r2 = [MIDBCore insertTrackWithMetadata:unk databasePath:dbPath targetLocation:@"Music/Downloads/UNK00001.mp3" preferredTemplateItemPID:0 usedFallbackLocation:NO forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(r2.succeeded, "empty meta defaulted cleanly");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM album WHERE album = '不明なアルバム';") == 1, "不明なアルバム created");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item_artist WHERE item_artist = '不明なアーティスト';") == 1, "不明なアーティスト created");
    char sql[128];
    snprintf(sql, sizeof(sql), "SELECT composer_pid FROM item WHERE item_pid = %lld;", (long long)r2.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "composer_pid 0 when empty");
    snprintf(sql, sizeof(sql), "SELECT composer_order_section FROM item WHERE item_pid = %lld;", (long long)r2.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 37, "composer_order_section 37 when empty");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_album_artist_reuse_and_unknown_fallbacks");
}

static void test_forced_failure_with_trigger_rolls_back_and_deletes_mp3(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t7");
    NSString *destDir = [tmp stringByAppendingPathComponent:@"Cache"];
    [[NSFileManager defaultManager] createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *dbPath = [tmp stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    NSString *srcMP3 = CreateDummyFile([tmp stringByAppendingPathComponent:@"src.mp3"], "ROLLBACK-MP3");
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t7.log"]];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template", "912c5abb.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    NSString *fn = nil, *copiedMP3 = nil;
    NSError *err = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcMP3 intoDestinationDir:destDir createIfMissing:NO grantBlock:nil outFilename:&fn outFullPath:&copiedMP3 logger:logger error:&err], "copy ok");

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Rollback Song";
    meta.artist = @"New Artist";
    meta.album = @"New Album";
    meta.durationSeconds = 60.0;
    meta.fileSize = 12;

    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta databasePath:dbPath targetLocation:fn preferredTemplateItemPID:3040241 usedFallbackLocation:NO forceFailBeforeCommit:YES logger:logger];
    TEST_ASSERT(!res.succeeded, "forced fail before commit returns NO");
    TEST_ASSERT([MIBackupManager removeFailedImportMP3AtPath:copiedMP3 logger:logger], "cleanup removes copied mp3");
    TEST_ASSERT(access(copiedMP3.fileSystemRepresentation, F_OK) != 0, "copied mp3 deleted");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item;") == 1, "item count unchanged after trigger rollback");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item_state;") == 2, "item_state count unchanged after trigger rollback");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM entity_revision;") == 4, "entity_revision count unchanged");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_forced_failure_with_trigger_rolls_back_and_deletes_mp3");
}

static void test_fts_failure_savepoint_isolated(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t8");
    NSString *dbPath = [tmp stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t8.log"]];

    BuildDeviceDDLFixture(dbPath, YES, YES);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template", "ABCD1234.m4a", "AAC", 1836069985, 256, 185, 250, 200, 1, 1, 8);
    sqlite3_close(db);

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"FTS Savepoint Song";
    meta.artist = @"Artist B";
    meta.album = @"Album B";
    meta.durationSeconds = 42.0;
    meta.fileSize = 1000;

    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta databasePath:dbPath targetLocation:@"XYZABCDE.mp3" preferredTemplateItemPID:3040241 usedFallbackLocation:NO forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(res.succeeded && res.warnings.count >= 1, "broken search isolated by savepoint");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM broken_search;") == 1, "broken_search rolled back");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item;") == 2, "main item committed");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_fts_failure_savepoint_isolated");
}

static void test_missing_extra_table_aborts(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t9");
    NSString *dbPath = [tmp stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t9.log"]];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template", "ABCD1234.m4a", "AAC", 1836069985, 256, 185, 250, 200, 1, 1, 8);
    ExecSQLOrDie(db, "DROP TABLE item_extra;");
    sqlite3_close(db);

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Missing Extra";
    meta.durationSeconds = 10.0;
    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta databasePath:dbPath targetLocation:@"NOEX0001.mp3" preferredTemplateItemPID:0 usedFallbackLocation:NO forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(!res.succeeded && QueryInt64(dbPath, "SELECT COUNT(*) FROM item;") == 1, "aborts cleanly when item_extra missing");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_missing_extra_table_aborts");
}

static void test_backup_manifest_retention_and_restore(void) {
    NSString *tmp = MakeTempDir(@"mi-v4-t10");
    NSString *libDir = [tmp stringByAppendingPathComponent:@"Library"];
    NSString *backupsRoot = [tmp stringByAppendingPathComponent:@"Backups"];
    [[NSFileManager defaultManager] createDirectoryAtPath:libDir withIntermediateDirectories:YES attributes:nil error:NULL];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"t10.log"]];

    NSString *dbPath = [libDir stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    NSString *walPath = [dbPath stringByAppendingString:@"-wal"];
    NSString *shmPath = [dbPath stringByAppendingString:@"-shm"];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template", "912c5abb.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);
    [@"WALDATA-ORIG-12345" writeToFile:walPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [@"SHMDATA-ORIG" writeToFile:shmPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    MIBackupInfo *latest = nil;
    for (int i = 0; i < 6; i++) {
        NSError *bErr = nil;
        latest = [MIBackupManager backupDatabaseAtPath:dbPath backupsRoot:backupsRoot appVersion:@"1.0.0" keepMaxCount:5 logger:logger error:&bErr];
        TEST_ASSERT(latest != nil, bErr.localizedDescription.UTF8String);
        usleep(5000);
    }

    NSArray *dirs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:backupsRoot error:NULL];
    TEST_ASSERT(dirs.count == 5 && latest.files.count == 3, "retention keeps last 5 backups with 3 files");

    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    ExecSQLOrDie(db, "DELETE FROM item;");
    sqlite3_close(db);
    [@"CORRUPTED-WAL" writeToFile:walPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    NSError *err = nil;
    MIBackupInfo *fetched = [MIBackupManager latestBackupInRoot:backupsRoot logger:logger error:&err];
    TEST_ASSERT(fetched != nil && [fetched.appVersion isEqualToString:@"1.0.0"], "appVersion 1.0.0 in manifest");
    TEST_ASSERT([MIBackupManager restoreBackup:fetched grantBlock:nil logger:logger error:&err], "restore succeeded");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item;") == 1, "DB restored");
    TEST_ASSERT([ReadTextFile(walPath) isEqualToString:@"WALDATA-ORIG-12345"], "-wal restored");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_backup_manifest_retention_and_restore");
}

static void test_verification_failure_logs_actual_state_and_item_values(void) {
    NSString *tmp = MakeTempDir(@"mi-v5-verfail");
    NSString *dbPath = [tmp stringByAppendingPathComponent:@"MediaLibrary.sqlitedb"];
    NSString *logPath = [tmp stringByAppendingPathComponent:@"verfail.log"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:logPath];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template", "912c5abb.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    // Simulate an unexpected trigger firing AFTER UPDATE ON item_state that leaves item_state inconsistent
    ExecSQLOrDie(db,
        "CREATE TRIGGER bad_override_after_state_fixup AFTER UPDATE OF is_library_added ON item_state "
        "WHEN NEW.item_pid != 3040241 BEGIN "
        "  UPDATE item_state SET is_library_added = 0, is_protected = 1, title = 'CORRUPT-STATE', location = 'BAD.m4a' "
        "  WHERE item_pid = NEW.item_pid;"
        "END;");
    sqlite3_close(db);

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Verify Fail Song";
    meta.artist = @"New Artist";
    meta.album = @"New Album";
    meta.durationSeconds = 90.0;
    meta.fileSize = 1234;

    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta
                                                 databasePath:dbPath
                                               targetLocation:@"VERIFY01.m4a"
                                     preferredTemplateItemPID:3040241
                                         usedFallbackLocation:NO
                                        forceFailBeforeCommit:NO
                                                       logger:logger];
    TEST_ASSERT(!res.succeeded, "verification catches corrupted item_state and rolls back");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item;") == 1, "rollback leaves item count unchanged");

    NSString *errMsg = res.errorMessage ?: @"";
    TEST_ASSERT([errMsg rangeOfString:@"stateTitle="].location != NSNotFound, "failure includes stateTitle");
    TEST_ASSERT([errMsg rangeOfString:@"CORRUPT-STATE"].location != NSNotFound, "failure shows actual corrupted stateTitle");
    TEST_ASSERT([errMsg rangeOfString:@"stateLoc=\"BAD.m4a\""].location != NSNotFound, "failure shows actual stateLoc");
    TEST_ASSERT([errMsg rangeOfString:@"is_protected=1"].location != NSNotFound, "failure shows actual is_protected=1");
    TEST_ASSERT([errMsg rangeOfString:@"is_library_added=0"].location != NSNotFound, "failure shows actual is_library_added=0");
    TEST_ASSERT([errMsg rangeOfString:@"item.in_my_library=1"].location != NSNotFound, "failure shows actual item.in_my_library=1");
    TEST_ASSERT([errMsg rangeOfString:@"base_location_id=200"].location != NSNotFound, "failure shows actual base_location_id=200");
    TEST_ASSERT([errMsg rangeOfString:@"remote_location_id=200"].location != NSNotFound, "failure shows actual remote_location_id=200");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_verification_failure_logs_actual_state_and_item_values");
}

static void test_metadata_edit_mapping_and_reuse(void) {
    NSString *tmp = MakeTempDir(@"mi-v10-meta");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template Song", "912c5abb.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"meta.log"]];
    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"Edited Title";
    meta.artist = @"Edited Artist";
    meta.album = @"Edited Album";
    meta.albumArtist = @"Album Collective";
    meta.genre = @"Synthwave";
    meta.composer = @"Composer X";
    meta.year = 2025;
    meta.trackNumber = 3;
    meta.trackCount = 12;
    meta.discNumber = 2;
    meta.discCount = 4;
    meta.durationSeconds = 215.0;
    meta.fileSize = 4096;
    meta.bitRateBps = 256000.0;
    meta.sampleRateHz = 48000.0;

    MIDBInsertResult *res = [MIDBCore insertTrackWithMetadata:meta
                                                 databasePath:dbPath
                                               targetLocation:@"EDIT0001.m4a"
                                     preferredTemplateItemPID:3040241
                                         usedFallbackLocation:NO
                                                    mediaRoot:mediaDir
                                                   grantBlock:nil
                                        forceFailBeforeCommit:NO
                                                       logger:logger];
    TEST_ASSERT(res.succeeded, res.errorMessage.UTF8String);

    char sql[256];
    snprintf(sql, sizeof(sql), "SELECT track_number FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 3, "item.track_number = 3");
    snprintf(sql, sizeof(sql), "SELECT disc_number FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 2, "item.disc_number = 2");
    snprintf(sql, sizeof(sql), "SELECT track_count FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 12, "item_extra.track_count = 12");
    snprintf(sql, sizeof(sql), "SELECT disc_count FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 4, "item_extra.disc_count = 4");
    snprintf(sql, sizeof(sql), "SELECT year FROM item_extra WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 2025, "item_extra.year = 2025");

    int64_t albPID = QueryInt64(dbPath, "SELECT album_pid FROM album WHERE album = 'Edited Album';");
    int64_t artPID = QueryInt64(dbPath, "SELECT item_artist_pid FROM item_artist WHERE item_artist = 'Edited Artist';");
    int64_t albArtPID = QueryInt64(dbPath, "SELECT album_artist_pid FROM album_artist WHERE album_artist = 'Album Collective';");
    int64_t genPID = QueryInt64(dbPath, "SELECT genre_id FROM genre WHERE genre = 'Synthwave';");
    int64_t compPID = QueryInt64(dbPath, "SELECT composer_pid FROM composer WHERE composer = 'Composer X';");
    TEST_ASSERT(albPID > 0 && artPID > 0 && albArtPID > 0 && genPID > 0 && compPID > 0, "all edited entities created");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT album_year FROM album WHERE album = 'Edited Album';") == 2025, "album.album_year = 2025");

    snprintf(sql, sizeof(sql), "SELECT album_pid FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == albPID, "item.album_pid linked");
    snprintf(sql, sizeof(sql), "SELECT genre_id FROM item WHERE item_pid = %lld;", (long long)res.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == genPID, "item.genre_id linked");

    // Reuse existing album & artist + empty fallback check
    MITrackMetadata *meta2 = [[MITrackMetadata alloc] init];
    meta2.title = @"Track Four";
    meta2.artist = @"Edited Artist";
    meta2.album = @"Edited Album";
    meta2.durationSeconds = 120.0;
    meta2.fileSize = 2048;
    MIDBInsertResult *res2 = [MIDBCore insertTrackWithMetadata:meta2 databasePath:dbPath targetLocation:@"EDIT0002.mp3" preferredTemplateItemPID:3040241 usedFallbackLocation:NO mediaRoot:mediaDir grantBlock:nil forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(res2.succeeded && res2.albumReused && res2.artistReused, "reused existing album and artist");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM album WHERE album = 'Edited Album';") == 1, "no duplicate album row");

    MITrackMetadata *emptyMeta = [[MITrackMetadata alloc] init];
    emptyMeta.title = @"No Artist Or Album";
    emptyMeta.durationSeconds = 60.0;
    emptyMeta.fileSize = 1000;
    MIDBInsertResult *res3 = [MIDBCore insertTrackWithMetadata:emptyMeta databasePath:dbPath targetLocation:@"EDIT0003.mp3" preferredTemplateItemPID:3040241 usedFallbackLocation:NO mediaRoot:mediaDir grantBlock:nil forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(res3.succeeded, "empty fallback succeeds");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item_artist WHERE item_artist = '不明なアーティスト';") == 1, "不明なアーティスト created");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM album WHERE album = '不明なアルバム';") == 1, "不明なアルバム created");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_metadata_edit_mapping_and_reuse");
}

static void test_artwork_registration_and_savepoint_isolation(void) {
    NSString *tmp = MakeTempDir(@"mi-v10-art");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template Artwork Song", "912c5abb.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    // Case A: Template artwork file exists under Media/iTunes_Control/iTunes/Artwork/Originals/AA/tok-1.jpg
    NSString *tmplArtFull = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/Artwork/Originals/AA/tok-1.jpg"];
    CreateDummyFile(tmplArtFull, "TEMPLATE-JPEG-BYTES");
    NSData *fakeJPEG = [NSData dataWithBytes:"\xFF\xD8\xFF\xE0" "FAKEJPEG" length:12];

    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"art.log"]];
    MITrackMetadata *m1 = [[MITrackMetadata alloc] init];
    m1.title = @"Artwork Song 1";
    m1.artist = @"Art Artist";
    m1.album = @"Art Album";
    m1.durationSeconds = 180.0;
    m1.fileSize = 2000;
    m1.artworkJPEGData = fakeJPEG;

    MIDBInsertResult *r1 = [MIDBCore insertTrackWithMetadata:m1
                                                databasePath:dbPath
                                              targetLocation:@"ARTSONG1.m4a"
                                    preferredTemplateItemPID:3040241
                                        usedFallbackLocation:NO
                                                   mediaRoot:mediaDir
                                                  grantBlock:nil
                                       forceFailBeforeCommit:NO
                                                      logger:logger];
    TEST_ASSERT(r1.succeeded && r1.artworkRegistered, "artwork registered on new item + album");
    TEST_ASSERT(r1.artworkFilePath.length > 0 && access(r1.artworkFilePath.fileSystemRepresentation, F_OK) == 0, "artwork jpeg written to resolved Artwork dir");
    TEST_ASSERT([r1.artworkFilePath.pathExtension isEqualToString:@"jpg"], "artwork file keeps .jpg extension");

    char sql[256];
    snprintf(sql, sizeof(sql), "SELECT artwork_token FROM artwork_token WHERE entity_pid = %lld;", (long long)r1.itemPID);
    NSString *tok1 = QueryText(dbPath, sql);
    TEST_ASSERT(tok1.length > 0, "item artwork_token created");
    snprintf(sql, sizeof(sql), "SELECT entity_type FROM artwork_token WHERE entity_pid = %lld;", (long long)r1.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "item entity_type=1 cloned from template item");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM best_artwork_token WHERE entity_pid = %lld AND available_artwork_token = '%s';", (long long)r1.itemPID, tok1.UTF8String);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "best_artwork_token created for item");

    int64_t albPID = QueryInt64(dbPath, "SELECT album_pid FROM album WHERE album = 'Art Album';");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM artwork_token WHERE entity_pid = %lld AND entity_type = 4 AND artwork_token = '%s';", (long long)albPID, tok1.UTF8String);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "album artwork_token created with entity_type=4 cloned");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM artwork WHERE artwork_token = '%s' AND relative_path LIKE 'Artwork/Originals/AA/%%.jpg';", tok1.UTF8String);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "artwork row inserted with relative_path");

    // Case B: Reused album already has artwork -> item gets new artwork token, album skips overwriting its existing artwork
    MITrackMetadata *m2 = [[MITrackMetadata alloc] init];
    m2.title = @"Artwork Song 2";
    m2.artist = @"Art Artist";
    m2.album = @"Art Album";
    m2.durationSeconds = 180.0;
    m2.fileSize = 2000;
    m2.artworkJPEGData = fakeJPEG;
    MIDBInsertResult *r2 = [MIDBCore insertTrackWithMetadata:m2
                                                databasePath:dbPath
                                              targetLocation:@"ARTSONG2.m4a"
                                    preferredTemplateItemPID:3040241
                                        usedFallbackLocation:NO
                                                   mediaRoot:mediaDir
                                                  grantBlock:nil
                                       forceFailBeforeCommit:NO
                                                      logger:logger];
    TEST_ASSERT(r2.succeeded && r2.artworkRegistered && r2.albumReused, "second track on reused album succeeds");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM artwork_token WHERE entity_pid = %lld;", (long long)r2.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 1, "second item got its own artwork_token");
    snprintf(sql, sizeof(sql), "SELECT artwork_token FROM artwork_token WHERE entity_pid = %lld;", (long long)albPID);
    TEST_ASSERT([QueryText(dbPath, sql) isEqualToString:tok1], "reused album kept original artwork token");

    // Case C: SAVEPOINT isolation when artwork SQL fails (track insert MUST still succeed and roll back ONLY artwork)
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    ExecSQLOrDie(db,
        "CREATE TRIGGER fail_best_artwork_trigger BEFORE INSERT ON best_artwork_token BEGIN "
        "  SELECT RAISE(ABORT, 'simulated artwork best_artwork_token failure'); "
        "END;");
    sqlite3_close(db);

    int64_t artCountBefore = QueryInt64(dbPath, "SELECT COUNT(*) FROM artwork;");
    MITrackMetadata *m3 = [[MITrackMetadata alloc] init];
    m3.title = @"Artwork Savepoint Fail Song";
    m3.artist = @"Savepoint Artist";
    m3.album = @"Savepoint Album";
    m3.durationSeconds = 100.0;
    m3.fileSize = 1500;
    m3.artworkJPEGData = fakeJPEG;
    MIDBInsertResult *r3 = [MIDBCore insertTrackWithMetadata:m3
                                                databasePath:dbPath
                                              targetLocation:@"ARTSP001.mp3"
                                    preferredTemplateItemPID:3040241
                                        usedFallbackLocation:NO
                                                   mediaRoot:mediaDir
                                                  grantBlock:nil
                                       forceFailBeforeCommit:NO
                                                      logger:logger];
    TEST_ASSERT(r3.succeeded, "main track succeeds even when artwork SAVEPOINT fails");
    TEST_ASSERT(!r3.artworkRegistered && r3.warnings.count >= 1, "artwork marked not registered with warning");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM artwork;") == artCountBefore, "artwork row rolled back by SAVEPOINT");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM artwork_token WHERE entity_pid = %lld;", (long long)r3.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "artwork_token rolled back cleanly by SAVEPOINT");

    // Case D: Unresolvable template artwork file -> skips cleanly, import still succeeds
    unlink(tmplArtFull.fileSystemRepresentation);
    MITrackMetadata *m4 = [[MITrackMetadata alloc] init];
    m4.title = @"Artwork Unresolved Song";
    m4.durationSeconds = 80.0;
    m4.fileSize = 1200;
    m4.artworkJPEGData = fakeJPEG;
    MIDBInsertResult *r4 = [MIDBCore insertTrackWithMetadata:m4 databasePath:dbPath targetLocation:@"ARTUNR01.mp3" preferredTemplateItemPID:3040241 usedFallbackLocation:NO mediaRoot:mediaDir grantBlock:nil forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(r4.succeeded && !r4.artworkRegistered, "unresolvable artwork path skips cleanly without failing import");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_artwork_registration_and_savepoint_isolation");
}

static void test_history_persistence_and_delete(void) {
    NSString *tmp = MakeTempDir(@"mi-v10-hist");
    NSString *mediaDir = [tmp stringByAppendingPathComponent:@"Media"];
    NSString *dbPath = [mediaDir stringByAppendingPathComponent:@"iTunes_Control/iTunes/MediaLibrary.sqlitedb"];
    NSString *histPath = [tmp stringByAppendingPathComponent:@"Documents/import-history.plist"];
    NSString *backupsRoot = [tmp stringByAppendingPathComponent:@"Backups"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[dbPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];

    BuildDeviceDDLFixture(dbPath, YES, NO);
    sqlite3 *db = NULL;
    assert(sqlite3_open(dbPath.fileSystemRepresentation, &db) == SQLITE_OK);
    SeedRealDeviceItem(db, 3040241, "Template Song", "912c5abb.movpkg", "m4a", 1836069985, 256, 0, 200, 200, 0, 1, 8);
    sqlite3_close(db);

    NSString *movpkgDir = [mediaDir stringByAppendingPathComponent:@"Music/Cache/912c5abb.movpkg"];
    [[NSFileManager defaultManager] createDirectoryAtPath:movpkgDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *srcFile = CreateDummyFile([tmp stringByAppendingPathComponent:@"hist.m4a"], "M4A-HISTORY-TEST");

    MILogger *logger = [[MILogger alloc] initWithLogFilePath:[tmp stringByAppendingPathComponent:@"hist.log"]];
    NSError *err = nil;
    MITemplateResolution *tmpl = [MIDBCore inspectTemplateForDatabaseAtPath:dbPath tempCopyDir:[tmp stringByAppendingPathComponent:@"ro"] mediaRoot:mediaDir grantBlock:nil logger:logger error:&err];
    TEST_ASSERT(tmpl != nil, "template ok");

    NSString *fn = nil, *fp = nil;
    TEST_ASSERT([MIBackupManager copyMP3SafelyFromPath:srcFile intoDestinationDir:tmpl.destinationDirectory createIfMissing:tmpl.usedFallback grantBlock:nil outFilename:&fn outFullPath:&fp logger:logger error:&err], "copy ok");
    NSString *loc = [MIDBCore deriveLocationFromTemplate:tmpl filename:fn];

    MITrackMetadata *meta = [[MITrackMetadata alloc] init];
    meta.title = @"History Track";
    meta.artist = @"History Artist";
    meta.album = @"History Album";
    meta.durationSeconds = 120.0;
    meta.fileSize = 16;
    MIDBInsertResult *ins = [MIDBCore insertTrackWithMetadata:meta databasePath:dbPath targetLocation:loc preferredTemplateItemPID:tmpl.templateItemPID usedFallbackLocation:tmpl.usedFallback mediaRoot:mediaDir grantBlock:nil forceFailBeforeCommit:NO logger:logger];
    TEST_ASSERT(ins.succeeded, "insert ok");

    MIHistoryEntry *entry = [[MIHistoryEntry alloc] init];
    entry.title = ins.verifiedTitle;
    entry.artist = meta.artist;
    entry.album = meta.album;
    entry.itemPID = ins.itemPID;
    entry.storedLocation = ins.storedLocation;
    entry.filePath = fp;
    entry.importedAtEpoch = 1765500000;
    TEST_ASSERT([MIHistoryManager appendEntry:entry toPath:histPath error:&err], "history appended");

    NSArray<MIHistoryEntry *> *loaded = [MIHistoryManager loadEntriesFromPath:histPath];
    MIHistoryEntry *firstHist = (MIHistoryEntry *)loaded.firstObject;
    TEST_ASSERT(loaded.count == 1 && firstHist.itemPID == ins.itemPID && [firstHist.title isEqualToString:@"History Track"], "history loaded back cleanly");
    TEST_ASSERT(firstHist.importedAtEpoch == 1765500000, "history timestamp round-tripped");

    // Failed DB delete rolls back & preserves DB rows and history entry
    TEST_ASSERT(![MIDBCore deleteTrackWithItemPID:ins.itemPID databasePath:dbPath forceFailBeforeCommit:YES logger:logger error:&err], "forced delete failure returns NO");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item;") == 2, "item count unchanged after failed delete");
    TEST_ASSERT([MIHistoryManager loadEntriesFromPath:histPath].count == 1, "history preserved on DB delete failure");

    // Backup-first + full DB delete + file removal + history removal
    MIBackupInfo *bk = [MIBackupManager backupDatabaseAtPath:dbPath backupsRoot:backupsRoot appVersion:@"1.0.0" keepMaxCount:5 logger:logger error:&err];
    TEST_ASSERT(bk != nil, "backup before delete ok");
    TEST_ASSERT([MIDBCore deleteTrackWithItemPID:ins.itemPID databasePath:dbPath forceFailBeforeCommit:NO logger:logger error:&err], err.localizedDescription.UTF8String);
    TEST_ASSERT([MIBackupManager removeFailedImportMP3AtPath:fp logger:logger], "copied file unlinked");
    TEST_ASSERT(access(fp.fileSystemRepresentation, F_OK) != 0, "file gone from disk");
    TEST_ASSERT([MIHistoryManager removeEntryWithItemPID:ins.itemPID fromPath:histPath error:&err], "history entry removed");

    char sql[128];
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM item WHERE item_pid = %lld;", (long long)ins.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item deleted");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM item_extra WHERE item_pid = %lld;", (long long)ins.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_extra deleted");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM item_state WHERE item_pid = %lld;", (long long)ins.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "item_state deleted");
    snprintf(sql, sizeof(sql), "SELECT COUNT(*) FROM entity_revision WHERE entity_pid = %lld;", (long long)ins.itemPID);
    TEST_ASSERT(QueryInt64(dbPath, sql) == 0, "entity_revision deleted");
    TEST_ASSERT(QueryInt64(dbPath, "SELECT COUNT(*) FROM item WHERE item_pid = 3040241;") == 1, "template item intact");
    TEST_ASSERT([MIHistoryManager loadEntriesFromPath:histPath].count == 0, "history empty after delete");

    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    TEST_PASS("test_history_persistence_and_delete");
}

static void test_signing_profile_parsing_and_classification(void) {
    // 1. Parse CMS-wrapped embedded.mobileprovision bytes (binary header/trailer around XML plist)
    const char *xmlPlist =
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<plist version=\"1.0\"><dict>"
        "<key>Name</key><string>SideStore Dev Profile</string>"
        "<key>ExpirationDate</key><date>2026-12-19T12:30:00Z</date>"
        "<key>ProvisionedDevices</key><array><string>00008130-DEV</string></array>"
        "<key>TeamIdentifier</key><array><string>ABC123DEF4</string></array>"
        "<key>DeveloperCertificates</key><array><data>RkFLRUNFUlg=</data></array>"
        "<key>Entitlements</key><dict>"
        "  <key>get-task-allow</key><true/>"
        "  <key>application-identifier</key><string>ABC123DEF4.com.katuneko.musicimporter</string>"
        "</dict>"
        "</dict></plist>";
    NSMutableString *wrapped = [NSMutableString string];
    [wrapped appendString:@"\x01\x02CMSHDR"];
    [wrapped appendString:[NSString stringWithUTF8String:xmlPlist]];
    [wrapped appendString:@"TRAILER\x03\x04"];
    NSData *rawCMS = [NSData dataWithBytes:wrapped.UTF8String length:strlen(wrapped.UTF8String)];

    NSDictionary *parsed = [MISigningDetector parseMobileProvisionData:rawCMS];
    TEST_ASSERT(parsed != nil, "parsed CMS-wrapped mobileprovision plist");
    TEST_ASSERT([[parsed objectForKey:@"Name"] isEqualToString:@"SideStore Dev Profile"], "profile Name parsed");
    TEST_ASSERT([[parsed objectForKey:@"ProvisionedDevices"] isKindOfClass:[NSArray class]], "ProvisionedDevices parsed");
    TEST_ASSERT([parsed objectForKey:@"ExpirationDate"] != nil, "ExpirationDate parsed");

    // 2. Development signing (ProvisionedDevices + live get-task-allow=true)
    NSDictionary *devEnts = @{
        @"get-task-allow": [NSNumber numberWithBool:YES],
        @"application-identifier": @"ABC123DEF4.com.katuneko.musicimporter",
        @"com.apple.developer.team-identifier": @"ABC123DEF4"
    };
    MISigningInfo *devInfo = [MISigningDetector classifyWithProfileDictionary:parsed entitlements:devEnts];
    TEST_ASSERT(devInfo.signingType == MISigningTypeDevelopment, "dev profile + get-task-allow=true -> Development");
    TEST_ASSERT([devInfo.signingLabel isEqualToString:@"開発署名"], "label is 開発署名");
    TEST_ASSERT(devInfo.hasProvisionedDevices && !devInfo.provisionsAllDevices, "flags match dev profile");
    TEST_ASSERT(devInfo.expirationDate != nil, "expiration date preserved");
    TEST_ASSERT([devInfo.teamIdentifier isEqualToString:@"ABC123DEF4"], "team ID extracted");

    // 3. Development signing via SecTask get-task-allow=true even without profile
    MISigningInfo *xcodeDev = [MISigningDetector classifyWithProfileDictionary:nil entitlements:@{ @"get-task-allow": [NSNumber numberWithBool:YES] }];
    TEST_ASSERT(xcodeDev.signingType == MISigningTypeDevelopment && [xcodeDev.signingLabel isEqualToString:@"開発署名"],
                "get-task-allow=true without profile -> 開発署名");

    // 4. Ad Hoc distribution profile (ProvisionedDevices present, live get-task-allow=false)
    NSDictionary *adHocProfile = @{
        @"Name": @"AdHoc Dist",
        @"ProvisionedDevices": @[ @"UDID-1", @"UDID-2" ],
        @"ExpirationDate": [NSDate dateWithTimeIntervalSince1970:1800000000],
        @"Entitlements": @{ @"get-task-allow": [NSNumber numberWithBool:NO] }
    };
    MISigningInfo *adHocInfo = [MISigningDetector classifyWithProfileDictionary:adHocProfile entitlements:@{ @"get-task-allow": [NSNumber numberWithBool:NO] }];
    TEST_ASSERT(adHocInfo.signingType == MISigningTypeDistribution && [adHocInfo.signingLabel isEqualToString:@"配布署名"],
                "AdHoc ProvisionedDevices + get-task-allow=false -> 配布署名");

    // 5. Enterprise / In-House distribution (ProvisionsAllDevices=true)
    NSDictionary *entProfile = @{
        @"Name": @"Enterprise InHouse",
        @"ProvisionsAllDevices": [NSNumber numberWithBool:YES],
        @"ExpirationDate": [NSDate dateWithTimeIntervalSince1970:1800000000],
        @"Entitlements": @{ @"get-task-allow": [NSNumber numberWithBool:NO] }
    };
    MISigningInfo *entInfo = [MISigningDetector classifyWithProfileDictionary:entProfile entitlements:@{ @"get-task-allow": [NSNumber numberWithBool:NO] }];
    TEST_ASSERT(entInfo.signingType == MISigningTypeDistribution && [entInfo.signingLabel isEqualToString:@"配布署名"],
                "ProvisionsAllDevices=true -> 配布署名");

    // 6. Absent profile & no get-task-allow -> Other (その他)
    MISigningInfo *otherInfo = [MISigningDetector classifyWithProfileDictionary:nil entitlements:@{}];
    TEST_ASSERT(otherInfo.signingType == MISigningTypeOther && [otherInfo.signingLabel isEqualToString:@"その他"],
                "absent profile + empty ents -> その他");
    TEST_ASSERT(otherInfo.expirationDate == nil, "no expiration when profile absent");

    // 7. Profile present without ProvisionedDevices / ProvisionsAllDevices / get-task-allow=true -> Other (その他)
    MISigningInfo *unclassInfo = [MISigningDetector classifyWithProfileDictionary:@{ @"Name": @"Generic" } entitlements:nil];
    TEST_ASSERT(unclassInfo.signingType == MISigningTypeOther && [unclassInfo.signingLabel isEqualToString:@"その他"],
                "profile missing dev/dist markers -> その他");

    // 8. Live detectCurrentAppSigningWithLogger logs internally without crashing
    NSString *tmp = MakeTempDir(@"mi-v10-sign");
    NSString *logPath = [tmp stringByAppendingPathComponent:@"sign.log"];
    MILogger *logger = [[MILogger alloc] initWithLogFilePath:logPath];
    MISigningInfo *liveHost = [MISigningDetector detectCurrentAppSigningWithLogger:logger];
    TEST_ASSERT(liveHost != nil && [ReadTextFile(logPath) rangeOfString:@"[Signing] type="].location != NSNotFound,
                "detectCurrentAppSigningWithLogger logs [Signing] line internally");
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

    TEST_PASS("test_signing_profile_parsing_and_classification");
}

int main(void) {
    @autoreleasepool {
        printf("Running MusicImporter 1.0.0 Device-DDL + Sync-Trigger + Artwork + History + Signing Host Tests...\n");
        test_device_ddl_counts_and_triggers_indexes_props();
        test_movpkg_dir_trigger_upsert_mp3_codec_and_pid_range();
        test_m4a_and_aac_import_extension_location_and_codec();
        test_pid_allocation_avoids_entity_revision_collision();
        test_template_priority_250_over_200_over_0_and_protection();
        test_downloads_250_bare_and_prefixed_and_f00_fallback();
        test_album_artist_reuse_and_unknown_fallbacks();
        test_forced_failure_with_trigger_rolls_back_and_deletes_mp3();
        test_fts_failure_savepoint_isolated();
        test_missing_extra_table_aborts();
        test_backup_manifest_retention_and_restore();
        test_verification_failure_logs_actual_state_and_item_values();
        test_metadata_edit_mapping_and_reuse();
        test_artwork_registration_and_savepoint_isolation();
        test_history_persistence_and_delete();
        test_signing_profile_parsing_and_classification();
        printf("Summary: %d passed, %d failed\n", gPassCount, gFailCount);
        return (gFailCount == 0) ? 0 : 1;
    }
}
