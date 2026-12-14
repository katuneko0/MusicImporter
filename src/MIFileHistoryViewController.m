// MusicImporter - Files edition history (GPL-3.0).

#import "MIFileHistoryViewController.h"
#import "MIHistoryManager.h"
#import "MIIslandToast.h"
#import <MediaPlayer/MediaPlayer.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MIFileHistoryViewController () <UISearchResultsUpdating, UIDocumentPickerDelegate>
@property (nonatomic, copy) NSArray<NSArray<MIHistoryEntry *> *> *groups;
@property (nonatomic, copy) NSArray<NSArray<MIHistoryEntry *> *> *visibleGroups;
@property (nonatomic, strong) UILabel *emptyLabel;
// Only the pushed recovery list has a selection. Keep it across search changes.
@property (nonatomic, strong) NSMutableSet<NSNumber *> *selectedIDs;
@property (nonatomic, copy) NSString *emptyMessage;
@end

@implementation MIFileHistoryViewController

// Keep both the legacy archive and user-selected copies separate from new exports.
static NSString *MIHistoryPath(NSString *name) {
    return [[[MIHistoryManager defaultHistoryFilePath] stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:name];
}

+ (BOOL)recordSavedTracks:(NSArray<MITrackMetadata *> *)tracks error:(NSError **)error {
    NSMutableArray *entries = [NSMutableArray array];
    for (MITrackMetadata *track in tracks) {
        MIHistoryEntry *entry = [MIHistoryEntry new];
        entry.title = track.title;
        entry.artist = track.artist ?: @"";
        entry.album = track.album;
        entry.storedLocation = @"";
        int64_t identifier;
        arc4random_buf(&identifier, sizeof(identifier));
        entry.itemPID = identifier ?: 1;
        [entries addObject:entry];
    }
    return [MIHistoryManager appendEntriesIfAbsent:entries toPath:MIHistoryPath(@"export-history.plist")
                                    outAddedCount:NULL error:error];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (self.selectedIDs) {
        self.title = @"過去の曲を探す";
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"復元"
            style:UIBarButtonItemStyleDone target:self action:@selector(restoreSelection)];
        self.navigationItem.rightBarButtonItem.enabled = NO;
        self.emptyMessage = @"ミュージックの曲を検索中…";
    } else {
        self.title = @"履歴";
        self.emptyMessage = @"保存した曲がここに表示されます。\n再インストール後は「過去の曲を探す」で\nミュージックから履歴を復元できます。";
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"過去の曲を探す"
            style:UIBarButtonItemStylePlain target:self action:@selector(findSongs)];
        __weak typeof(self) weakSelf = self;
        UIAction *archive = [UIAction actionWithTitle:@"バックアップから読み込む" image:[UIImage systemImageNamed:@"doc"]
            identifier:nil handler:^(__unused UIAction *action) { [weakSelf pickArchive]; }];
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
            menu:[UIMenu menuWithChildren:@[archive]]];
    }
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.hidesNavigationBarDuringPresentation = NO;
    search.searchBar.placeholder = @"曲名・アーティスト・アルバム";
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    self.emptyLabel = [UILabel new];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.textColor = UIColor.secondaryLabelColor;
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
    self.tableView.backgroundView = self.emptyLabel;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"history"];
    if (self.selectedIDs) {
        search.searchBar.userInteractionEnabled = NO;
        [self updateSearchResultsForSearchController:search];
        [self scanLibrary];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!self.selectedIDs) [self reloadHistory];
}

- (void)reloadHistory {
    NSArray *saved = [MIHistoryManager loadEntriesFromPath:MIHistoryPath(@"export-history.plist")];
    NSArray *original = [MIHistoryManager loadEntriesFromPath:MIHistoryManager.defaultHistoryFilePath];
    NSArray *restored = [MIHistoryManager loadEntriesFromPath:MIHistoryPath(@"restored-history.plist")];
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (MIHistoryEntry *item in [restored arrayByAddingObjectsFromArray:original]) {
        byID[@(item.itemPID)] = item;
    }
    NSSortDescriptor *newest = [NSSortDescriptor sortDescriptorWithKey:@"importedAtEpoch" ascending:NO];
    self.groups = @[saved, [byID.allValues sortedArrayUsingDescriptors:@[newest]]];
    [self updateSearchResultsForSearchController:self.navigationItem.searchController];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)controller {
    NSString *query = [controller.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSPredicate *match = [NSPredicate predicateWithBlock:^BOOL(MIHistoryEntry *item, NSDictionary *bindings) {
        (void)bindings;
        return [item.title localizedStandardContainsString:query] || [item.artist localizedStandardContainsString:query]
            || [item.album localizedStandardContainsString:query];
    }];
    NSMutableArray *groups = [NSMutableArray array];
    NSUInteger count = 0;
    for (NSArray *group in self.groups) {
        NSArray *visible = query.length ? [group filteredArrayUsingPredicate:match] : group;
        count += visible.count;
        [groups addObject:visible];
    }
    self.visibleGroups = groups;
    self.emptyLabel.hidden = count > 0;
    self.emptyLabel.text = query.length ? @"一致する曲がありません" : self.emptyMessage;
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return self.visibleGroups.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    return self.visibleGroups[section].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    NSUInteger count = self.visibleGroups[section].count;
    if (!count) return nil;
    if (self.selectedIDs) {
        return [NSString stringWithFormat:@"復元候補  ·  %lu曲\nほかの方法で同期した曲も含まれます。履歴に戻す曲を選んでください。", (unsigned long)count];
    }
    return [NSString stringWithFormat:@"%@  ·  %lu曲", section == 0 ? @"ファイルに保存" : @"インポート履歴", (unsigned long)count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"history" forIndexPath:path];
    MIHistoryEntry *item = self.visibleGroups[path.section][path.row];
    UIListContentConfiguration *content = [cell defaultContentConfiguration];
    content.image = [UIImage systemImageNamed:!self.selectedIDs && path.section == 0 ? @"folder.fill" : @"music.note"];
    content.imageProperties.tintColor = self.view.tintColor;
    content.text = item.title;
    content.textProperties.numberOfLines = 2;
    content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    NSMutableArray *details = [NSMutableArray array];
    if (item.artist.length) [details addObject:item.artist];
    if (item.album.length) [details addObject:item.album];
    if (item.importedAtEpoch > 0) {
        [details addObject:[NSDateFormatter localizedStringFromDate:item.importedDate
            dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle]];
    }
    content.secondaryText = [details componentsJoinedByString:@"  ·  "];
    content.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    content.secondaryTextProperties.numberOfLines = 0;
    cell.contentConfiguration = content;
    cell.selectionStyle = self.selectedIDs ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.accessoryType = [self.selectedIDs containsObject:@(item.itemPID)] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)findSongs {
    self.navigationItem.searchController.active = NO;
    self.navigationItem.searchController.searchBar.text = @"";
    MIFileHistoryViewController *list = [[MIFileHistoryViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.selectedIDs = [NSMutableSet set];
    list.hidesBottomBarWhenPushed = YES;
    [self.navigationController pushViewController:list animated:YES];
}

static NSMutableSet<NSNumber *> *MIKnownIDs(NSArray<MIHistoryEntry *> *restored) {
    NSArray *original = [MIHistoryManager loadEntriesFromPath:MIHistoryManager.defaultHistoryFilePath];
    NSMutableSet *known = [NSMutableSet set];
    for (MIHistoryEntry *entry in [original arrayByAddingObjectsFromArray:restored]) {
        [known addObject:@(entry.itemPID)];
    }
    return known;
}

static NSArray<MIHistoryEntry *> *MICandidates(NSArray<MPMediaItem *> *songs, NSMutableSet<NSNumber *> *known) {
    NSMutableArray *entries = [NSMutableArray array];
    for (MPMediaItem *song in songs) {
        @autoreleasepool {
            int64_t pid = (int64_t)song.persistentID;
            if (!pid || [known containsObject:@(pid)] || song.isCloudItem || song.hasProtectedAsset || song.isPreorder) continue;
            [known addObject:@(pid)];
            MIHistoryEntry *item = [MIHistoryEntry new];
            item.itemPID = pid;
            item.title = song.title.length ? song.title : @"タイトル不明";
            item.artist = song.artist ?: @"";
            item.album = song.albumTitle;
            item.storedLocation = @"";
            item.importedAtEpoch = MAX(0, (int64_t)song.dateAdded.timeIntervalSince1970);
            [entries addObject:item];
        }
    }
    return [entries sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"importedAtEpoch" ascending:NO]]];
}

- (void)scanLibrary {
    __weak typeof(self) weakSelf = self;
    [MPMediaLibrary requestAuthorization:^(MPMediaLibraryAuthorizationStatus status) {
        if (status != MPMediaLibraryAuthorizationStatusAuthorized) {
            dispatch_async(dispatch_get_main_queue(), ^{
                MIFileHistoryViewController *list = weakSelf;
                list.emptyMessage = status == MPMediaLibraryAuthorizationStatusRestricted
                    ? @"この端末ではミュージックへのアクセスが制限されています。"
                    : @"「設定」→「プライバシーとセキュリティ」→\n「メディアとApple Music」でアクセスを許可し、\nもう一度「過去の曲を探す」を開いてください。";
                [list updateSearchResultsForSearchController:list.navigationItem.searchController];
            });
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSArray *songs = MPMediaQuery.songsQuery.items;
            NSArray *restored = [MIHistoryManager loadEntriesFromPath:MIHistoryPath(@"restored-history.plist")];
            NSArray *items = MICandidates(songs, MIKnownIDs(restored));
            dispatch_async(dispatch_get_main_queue(), ^{
                MIFileHistoryViewController *list = weakSelf;
                list.emptyMessage = songs ? @"復元できる新しい曲はありません。\n端末のミュージックに残っている\n保護されていない曲が対象です。"
                                          : @"ミュージックの曲を取得できませんでした。\n時間をおいてもう一度お試しください。";
                list.groups = @[items];
                list.navigationItem.searchController.searchBar.userInteractionEnabled = items.count > 0;
                [list updateSearchResultsForSearchController:list.navigationItem.searchController];
            });
        });
    }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (!self.selectedIDs) return;
    NSNumber *pid = @(self.visibleGroups[path.section][path.row].itemPID);
    if ([self.selectedIDs containsObject:pid]) {
        [self.selectedIDs removeObject:pid];
    } else {
        [self.selectedIDs addObject:pid];
    }
    [tableView reconfigureRowsAtIndexPaths:@[path]];
    UIBarButtonItem *button = self.navigationItem.rightBarButtonItem;
    button.enabled = self.selectedIDs.count > 0;
    button.title = button.enabled ? [NSString stringWithFormat:@"復元 (%lu)", (unsigned long)self.selectedIDs.count] : @"復元";
}

- (void)restoreSelection {
    NSMutableArray *selected = [NSMutableArray array];
    for (MIHistoryEntry *entry in self.groups.firstObject) {
        if ([self.selectedIDs containsObject:@(entry.itemPID)]) [selected addObject:entry];
    }
    self.navigationItem.searchController.active = NO;
    if ([self restoreEntries:selected]) [self.navigationController popViewControllerAnimated:YES];
}

- (void)pickArchive {
    self.navigationItem.searchController.active = NO;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypePropertyList] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (!urls.count) return;
    NSArray *items = [MIHistoryManager loadEntriesFromPath:urls.firstObject.path];
    if (!items.count) {
        [MIIslandToast showType:MIIslandToastTypeError title:@"履歴を読み込めませんでした"
                        message:@"旧版の import-history.plist を選んでください。"];
        return;
    }
    if ([self restoreEntries:items]) {
        self.navigationItem.searchController.searchBar.text = @"";
        [self reloadHistory];
    }
}

static BOOL MIRestoreHistory(NSArray<MIHistoryEntry *> *items, NSString *path, NSUInteger *added, NSError **error) {
    NSArray *restored = [MIHistoryManager loadEntriesFromPath:path];
    NSMutableSet *known = MIKnownIDs(restored);
    NSMutableArray *newItems = [NSMutableArray array];
    for (MIHistoryEntry *item in items) {
        if ([known containsObject:@(item.itemPID)]) continue;
        [known addObject:@(item.itemPID)];
        item.filePath = nil;
        item.storedLocation = @"";
        [newItems addObject:item];
    }
    // Unlike a new export, a recovered song with no known date must stay undated.
    *added = newItems.count;
    return !newItems.count || [MIHistoryManager saveEntries:[newItems arrayByAddingObjectsFromArray:restored] toPath:path error:error];
}

- (BOOL)restoreEntries:(NSArray<MIHistoryEntry *> *)items {
    NSError *error = nil;
    NSUInteger added = 0;
    if (!MIRestoreHistory(items, MIHistoryPath(@"restored-history.plist"), &added, &error)) {
        [MIIslandToast showType:MIIslandToastTypeError title:@"履歴を復元できませんでした" message:error.localizedDescription];
        return NO;
    }
    [MIIslandToast showType:MIIslandToastTypeSuccess title:@"履歴を復元しました"
                    message:added ? [NSString stringWithFormat:@"%lu曲を追加しました。", (unsigned long)added] : @"すべて登録済みです。"];
    return YES;
}

@end
