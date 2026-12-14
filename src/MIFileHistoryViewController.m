// MusicImporter - Files edition history (GPL-3.0).

#import "MIFileHistoryViewController.h"
#import "MIHistoryManager.h"
#import "MIIslandToast.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MIFileHistoryViewController () <UISearchResultsUpdating, UIDocumentPickerDelegate>
@property (nonatomic, copy) NSArray<NSArray<MIHistoryEntry *> *> *groups;
@property (nonatomic, copy) NSArray<NSArray<MIHistoryEntry *> *> *visibleGroups;
@property (nonatomic, strong) UILabel *emptyLabel;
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
    self.title = @"履歴";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"履歴を読み込む"
        style:UIBarButtonItemStylePlain target:self action:@selector(pickArchive)];
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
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
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadHistory];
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
    self.emptyLabel.text = query.length ? @"一致する曲がありません" :
        @"保存した曲がここに表示されます。\n以前の履歴は「履歴を読み込む」から\n追加できます。";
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
    return [NSString stringWithFormat:@"%@  ·  %lu曲", section == 0 ? @"ファイルに保存" : @"インポート履歴", (unsigned long)count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"history" forIndexPath:path];
    MIHistoryEntry *item = self.visibleGroups[path.section][path.row];
    UIListContentConfiguration *content = [cell defaultContentConfiguration];
    content.image = [UIImage systemImageNamed:path.section == 0 ? @"folder.fill" : @"music.note"];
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
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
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
    NSMutableSet *known = [NSMutableSet set];
    for (MIHistoryEntry *item in self.groups.lastObject) [known addObject:@(item.itemPID)];
    NSMutableArray *newItems = [NSMutableArray array];
    for (MIHistoryEntry *item in items) {
        if ([known containsObject:@(item.itemPID)]) continue;
        item.filePath = nil;
        item.storedLocation = @"";
        [newItems addObject:item];
    }
    NSError *error = nil;
    NSUInteger added = 0;
    if (!items.count || ![MIHistoryManager appendEntriesIfAbsent:newItems toPath:MIHistoryPath(@"restored-history.plist")
                                                outAddedCount:&added error:&error]) {
        [MIIslandToast showType:MIIslandToastTypeError title:@"履歴を読み込めませんでした"
                        message:error.localizedDescription ?: @"旧版の import-history.plist を選んでください。"];
        return;
    }
    self.navigationItem.searchController.searchBar.text = @"";
    [self reloadHistory];
    [MIIslandToast showType:MIIslandToastTypeSuccess title:@"履歴を読み込みました"
                    message:added ? [NSString stringWithFormat:@"%lu曲を追加しました。", (unsigned long)added] : @"すべて登録済みです。"];
}

@end
