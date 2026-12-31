// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Japanese (`ja`).
class AppLocalizationsJa extends AppLocalizations {
  AppLocalizationsJa([String locale = 'ja']) : super(locale);

  @override
  String get librarySeriesBadge => 'シリーズ';

  @override
  String librarySeriesProgress(int read, int total) {
    return '$total冊中$read冊読了';
  }

  @override
  String get librarySeriesCandidatesHint =>
      'これらの本はシリーズ名が同じですが、著者がありません。まとめると1つのシリーズとして読めます。';

  @override
  String librarySeriesCandidateBooks(int count) {
    return '$count冊';
  }

  @override
  String librarySeriesCandidateRunBooks(String run, int count) {
    return 'ボリューム $run・$count冊';
  }

  @override
  String get librarySeriesGroupAction => 'シリーズにまとめる';

  @override
  String get libraryViewLabel => 'ライブラリの表示';

  @override
  String get libraryCollections => 'コレクション';

  @override
  String get libraryCollectionsByName => '名前順';

  @override
  String get libraryCollectionsEmpty => 'コレクションはまだありません';

  @override
  String get libraryCollectionsNoMatches => '一致するコレクションはありません';

  @override
  String get searchCollectionsPlaceholder => 'コレクション名を検索';

  @override
  String get libraryCollectionsNoMatchesBody => '検索に一致するコレクション名はありません。';

  @override
  String get libraryCollectionAddEllipsis => 'コレクションに追加…';

  @override
  String libraryCollectionPickerTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count冊をコレクションに追加',
      one: 'コレクションに追加',
    );
    return '$_temp0';
  }

  @override
  String get libraryCollectionPickerHint => '本は末尾に追加されます。すでに入っている本は、その位置のままです。';

  @override
  String get libraryCollectionPickerNew => '新しいコレクション…';

  @override
  String get libraryCollectionPickerIn => 'このコレクションに入っています';

  @override
  String get libraryCollectionRemoveBook => 'コレクションから外す';

  @override
  String get libraryCollectionUnread =>
      '本を読み取れず、識別できませんでした。接続を確認してから、もう一度お試しください。';

  @override
  String get libraryCollectionNew => '新しいコレクション';

  @override
  String get libraryCollectionNoBooks => 'まだ本がありません';

  @override
  String get libraryCollectionEmptyBody => '追加した本がここに表示されます。';

  @override
  String get libraryCollectionAddFromLibrary => 'ライブラリから追加';

  @override
  String libraryCollectionAddingTo(String name) {
    return '$nameに追加';
  }

  @override
  String libraryCollectionAddBooks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count冊を追加',
      zero: '本を追加',
    );
    return '$_temp0';
  }

  @override
  String get libraryCollectionHeld => 'このコレクションにあります';

  @override
  String libraryCollectionBookCount(int count) {
    return '$count冊';
  }

  @override
  String get libraryCollectionSortDirection => '並び順';

  @override
  String get libraryCollectionSortAToZ => '昇順';

  @override
  String get libraryCollectionSortZToA => '降順';

  @override
  String get libraryCollectionSortOldestFirst => '古い順';

  @override
  String get libraryCollectionSortNewestFirst => '新しい順';

  @override
  String get libraryCollectionActions => 'コレクションの操作';

  @override
  String get libraryCollectionRename => '名前を変更…';

  @override
  String get libraryCollectionRenameTitle => 'コレクション名を変更';

  @override
  String get libraryCollectionDelete => 'コレクションを削除…';

  @override
  String get libraryCollectionName => '名前';

  @override
  String get libraryCollectionCreate => '作成';

  @override
  String get libraryCollectionNameTaken => '同じ名前のコレクションがあります。';

  @override
  String get libraryCollectionChanged => 'コレクションが変更されました。もう一度確認してください。';

  @override
  String libraryCollectionDeleteTitle(String name) {
    return '「$name」を削除しますか？';
  }

  @override
  String get libraryCollectionDeleteBody => 'コレクションだけが削除されます。本はライブラリに残ります。';

  @override
  String get libraryCollectionDeleteAction => '削除';

  @override
  String get librarySeriesUngroupAction => 'まとめを解除';

  @override
  String get librarySeriesTreatAsOneAction => 'ひとつのシリーズにする';

  @override
  String librarySeriesCandidateRunsBooks(int runs, int count) {
    return 'ボリューム$runs種・$count冊';
  }

  @override
  String get librarySeriesUseSourceMetadata => 'ファイルのメタデータに戻す';

  @override
  String librarySeriesLine(String series, String position) {
    return '$series・$position';
  }

  @override
  String librarySeriesPosition(String number) {
    return '$number冊目';
  }

  @override
  String librarySeriesVolumePosition(String number) {
    return '第$number巻';
  }

  @override
  String librarySeriesChapterPosition(String number) {
    return '第$number話';
  }

  @override
  String get librarySeriesVolumesShelf => '単行本';

  @override
  String get librarySeriesChaptersShelf => '各話';

  @override
  String get librarySeriesBooksShelf => '書籍';

  @override
  String get librarySeriesOrderUnresolved =>
      '番号の付け方が異なるため、番号のある書籍はタイトル順で表示しています。';

  @override
  String librarySeriesMissingBooks(String list) {
    return '未所蔵の書籍：$list';
  }

  @override
  String get librarySeriesOtherShelf => 'その他';

  @override
  String librarySeriesMissingVolumes(String ranges) {
    return '欠けている巻：$ranges';
  }

  @override
  String librarySeriesMissingChapters(String ranges) {
    return '欠けている話：$ranges';
  }

  @override
  String librarySeriesMissingMore(String ranges, String count) {
    return '$rangesほか$count件';
  }

  @override
  String get librarySeriesMissingSeparator => '、';

  @override
  String get librarySelectAction => '選択';

  @override
  String librarySelectionCount(int count) {
    return '$count冊を選択';
  }

  @override
  String get librarySelectAll => 'すべて選択';

  @override
  String get librarySelectThrough => 'ここまで選択…';

  @override
  String get librarySelectionCollect => 'コレクション';

  @override
  String get librarySelectionRemove => '外す';

  @override
  String get librarySelectThroughHint => '範囲の最後の本を選んでください';

  @override
  String get librarySelectionEnd => '選択を終了';

  @override
  String get librarySeriesAdd => 'シリーズに追加';

  @override
  String get librarySeriesAddEllipsis => 'シリーズに追加…';

  @override
  String get librarySeriesRemove => 'シリーズから外す';

  @override
  String get librarySeriesEditEllipsis => 'シリーズを編集…';

  @override
  String get librarySeriesEditTitle => 'シリーズを編集';

  @override
  String get librarySeriesEditNone => 'この本はシリーズに入っていません。';

  @override
  String get librarySeriesEditConflict => '情報源によって巻数が異なります。どちらかを却下すると決まります。';

  @override
  String librarySeriesEditEither(String values, String last) {
    return '$valuesまたは$last';
  }

  @override
  String get librarySeriesEditSourceEpub3 => 'EPUB 3 メタデータ';

  @override
  String get librarySeriesEditSourceCalibre => 'calibre メタデータ';

  @override
  String get librarySeriesEditSourceComicInfo => 'ComicInfo';

  @override
  String get librarySeriesEditSourceCatalog => 'カタログからの入手';

  @override
  String get librarySeriesEditKept => 'シリーズを分けたときの巻数を、分割を解除するまで保ちます。';

  @override
  String get librarySeriesEditOutside => 'この本はこのシリーズに入っていません。';

  @override
  String get librarySeriesEditReject => '却下';

  @override
  String get librarySeriesEditRestore => '元に戻す';

  @override
  String get librarySeriesEditRejected => '却下済み';

  @override
  String get librarySeriesEditAddAnother => '別のシリーズに追加…';

  @override
  String get librarySeriesEditDone => '完了';

  @override
  String get librarySeriesEditOpen => 'シリーズを開く';

  @override
  String get librarySeriesEditHere => 'このページ';

  @override
  String get libraryGenreEditEllipsis => 'ジャンルを編集…';

  @override
  String get libraryGenreEditTitle => 'ジャンルを編集';

  @override
  String get libraryGenreEditSourceCatalog => 'カタログから';

  @override
  String get libraryGenreEditSourceFile => 'ファイルから';

  @override
  String get libraryGenreEditSourceReader => '自分で設定';

  @override
  String get libraryGenreEditSourceNone => '未設定';

  @override
  String get libraryGenreEditSourceMixed => 'ファイルごとに異なる';

  @override
  String get libraryGenreEditPrimaryHint => '最初に選んだジャンルが主ジャンルになります。';

  @override
  String get libraryGenreEditPrimaryLabel => '主ジャンル';

  @override
  String get libraryGenreEditUseSource => '情報源の値に戻す';

  @override
  String get libraryGenreEditSave => '保存';

  @override
  String librarySeriesOpen(String name) {
    return '$nameを開く';
  }

  @override
  String get librarySeriesMerge => '別のシリーズに統合…';

  @override
  String get librarySeriesRename => 'シリーズ名を変更…';

  @override
  String get librarySeriesRenameTitle => 'シリーズ名を変更';

  @override
  String get librarySeriesRenameSave => '保存';

  @override
  String get librarySeriesClearName => '元の名前に戻す';

  @override
  String get librarySeriesChanged => 'このシリーズは変更されました。もう一度確認してください。';

  @override
  String get librarySeriesActions => 'シリーズの操作';

  @override
  String librarySeriesPickerAddTitle(int count) {
    return '$count冊をシリーズに追加';
  }

  @override
  String librarySeriesPickerMergeTitle(String name) {
    return '$nameの統合先…';
  }

  @override
  String get librarySeriesPickerAddHint => 'ファイルは変更されません。';

  @override
  String get librarySeriesPickerMergeHint => '本は選んだシリーズに移ります。メモはそれぞれの本に残ります。';

  @override
  String get librarySeriesPickerSearch => 'シリーズを検索';

  @override
  String get librarySeriesPickerNew => '新しいシリーズ…';

  @override
  String get librarySeriesPickerNewHint => '次に名前を付けます';

  @override
  String get librarySeriesPickerYours => 'シリーズ';

  @override
  String get librarySeriesPickerNone => '一致するシリーズはありません';

  @override
  String get librarySeriesFilesChanged => '選択中に本が変更されました。もう一度選択してください。';

  @override
  String librarySeriesFileUnreadable(String name) {
    return '「$name」を読み取れず、識別できませんでした。接続を確認してから、もう一度お試しください。';
  }

  @override
  String get librarySeriesPickerFailed => 'シリーズを読み込めませんでした。もう一度お試しください。';

  @override
  String get librarySeriesPickerName => 'シリーズ名';

  @override
  String get librarySeriesPickerCreate => 'シリーズを作成';

  @override
  String librarySeriesBooks(int count) {
    return '$count冊';
  }

  @override
  String get librarySeriesSplitOff => '分割…';

  @override
  String get librarySeriesSplitTitle => '2つのシリーズに分ける';

  @override
  String get librarySeriesSplitHint => 'ファイルは変更されません。分割はあとで元に戻せます。';

  @override
  String librarySeriesSplitChosen(int count) {
    return '選んだ$count冊';
  }

  @override
  String librarySeriesSplitRest(int count) {
    return '残りの$count冊';
  }

  @override
  String get librarySeriesSplitAction => '分ける';

  @override
  String get librarySeriesSplitUndo => '分割を元に戻す';

  @override
  String get libraryTitle => 'ライブラリ';

  @override
  String libraryCheckingSource(String source) {
    return '$sourceを確認中';
  }

  @override
  String libraryDiscoveryCount(int index, int total, int books) {
    return '接続先 $index/$total · $books冊を検出';
  }

  @override
  String get libraryCheckCancelled => 'ライブラリの確認をキャンセルしました。';

  @override
  String get searchLibraryPlaceholder => 'タイトル・著者を検索...';

  @override
  String get filterAll => 'すべて';

  @override
  String get filterAllBooks => 'すべての本';

  @override
  String get filterSettings => '設定';

  @override
  String get addBooksAction => '本を追加';

  @override
  String get cancelImportAction => 'キャンセル';

  @override
  String get cancelOperationTooltip => '操作をキャンセル';

  @override
  String get refreshLibraryTooltip => 'ライブラリを更新';

  @override
  String get cardUnknownAuthor => '著者不明';

  @override
  String get cardNotStarted => '未読';

  @override
  String get cardFinished => '読了';

  @override
  String cardPercentRead(int percentage) {
    return '$percentage%';
  }

  @override
  String cardCoverSemantics(String title) {
    return '$titleの表紙';
  }

  @override
  String cardTitleByAuthorSemantics(String title, String author) {
    return '$title、$author';
  }

  @override
  String get cardActionsTooltip => '本の操作';

  @override
  String get cardRemoveFromLibrary => 'ライブラリから削除';

  @override
  String get cardRemoveManagedCopy => 'コピーも削除';

  @override
  String get cardRemoving => '削除中…';

  @override
  String get libraryLoadingMore => 'さらに読み込み中…';

  @override
  String get libraryContinueReading => '読書を続ける';

  @override
  String get libraryContinue => '続きを読む';

  @override
  String libraryPercentComplete(int percentage) {
    return '$percentage% 完了';
  }

  @override
  String get librarySearchResults => '検索結果';

  @override
  String get libraryEmptyHeading => 'すべての本に静かな居場所を';

  @override
  String get libraryEmptyBody => 'ライブラリに本がありません。ファイルを追加してください。';

  @override
  String get libraryNoMatchesHeading => '一致する本はありません';

  @override
  String get libraryNoMatchesBody => '検索条件に一致する本はありません。';

  @override
  String get libraryAddFirstBooks => '最初の本を追加';

  @override
  String get libraryRetry => '再試行';

  @override
  String get libraryCleanupPending => '一時的な取り込みデータをまだ削除できませんでした。';

  @override
  String get libraryCleanupRetry => 'クリーンアップを再試行';

  @override
  String get libraryDeletionPending => '本を削除しました。プライベートコピーは後で削除されます。';

  @override
  String get libraryDeletionDismiss => '閉じる';

  @override
  String noticeImportSucceeded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count冊を取り込みました。',
    );
    return '$_temp0';
  }

  @override
  String get noticeImportPartialTitle => '一部の本を取り込めませんでした。';

  @override
  String get noticeImportFailedTitle => '取り込みを完了できませんでした。';

  @override
  String get noticeSettingsSaved => 'リーダー設定を保存しました。';

  @override
  String get noticeSettingsSaveFailed => 'リーダー設定を保存できませんでした。';

  @override
  String get noticeBookRemoved => '本を削除しました。';

  @override
  String get noticeBookRemovalFailed => '本を削除できませんでした。';

  @override
  String get noticeRetry => '再試行';

  @override
  String get noticeDismiss => '閉じる';

  @override
  String get readerBackToLibrary => 'ライブラリに戻る';

  @override
  String get readerFallbackTitle => 'リーダー';

  @override
  String get readerContentsAction => '目次';

  @override
  String get readerAppearanceAction => '表示設定';

  @override
  String get readerNotesAction => 'ノート';

  @override
  String get readerCloseNotes => 'ノートを閉じる';

  @override
  String get readerBookmarkPage => 'このページをブックマーク';

  @override
  String get readerRemoveBookmark => 'ブックマークを外す';

  @override
  String get readerOpeningDocument => 'ドキュメントを開いています…';

  @override
  String get readerNoBookOpen => '本が開かれていません';

  @override
  String readerPercentStatus(int percentage) {
    return '$percentage%';
  }

  @override
  String readerPageStatus(int percentage, int page) {
    return '$percentage% · $pageページ';
  }

  @override
  String readerPageRangeStatus(int percentage, int first, int last) {
    return '$percentage% · $first～$lastページ';
  }

  @override
  String readerChapterStatus(int percentage, int chapter) {
    return '$percentage% · 第$chapter章';
  }

  @override
  String readerChapterRangeStatus(int percentage, int first, int last) {
    return '$percentage% · $first～$last章';
  }

  @override
  String readerPageOfStatus(int percentage, int page, int total) {
    return '$percentage% · $page / $totalページ';
  }

  @override
  String readerPageRangeOfStatus(
    int percentage,
    int first,
    int last,
    int total,
  ) {
    return '$percentage% · $first～$last / $totalページ';
  }

  @override
  String readerChapterOfStatus(int percentage, int chapter, int total) {
    return '$percentage% · 第$chapter章 / 全$total章';
  }

  @override
  String readerChapterRangeOfStatus(
    int percentage,
    int first,
    int last,
    int total,
  ) {
    return '$percentage% · $first～$last章 / 全$total章';
  }

  @override
  String get readerPreviousPage => '前のページ';

  @override
  String get readerNextPage => '次のページ';

  @override
  String get readerRetryOpen => '再試行';

  @override
  String get readerMissingBook => 'この本は以前の場所に見つかりませんでした。';

  @override
  String get readerLocateFile => 'ファイルを探す…';

  @override
  String get readerRemoveFromLibrary => 'ライブラリから削除';

  @override
  String get readerContentsSubheading => '章と保存した場所';

  @override
  String get readerCloseContents => '目次を閉じる';

  @override
  String get readerChaptersHeading => '章';

  @override
  String readerPageEntry(int page) {
    return '$pageページ';
  }

  @override
  String readerChapterNumber(int number) {
    return '第$number章';
  }

  @override
  String readerBookmarksHeading(int count) {
    return 'ブックマーク · $count';
  }

  @override
  String get readerNoBookmarks => 'ブックマークはありません';

  @override
  String get readerBookmarkEmptyHint => 'ページを保存すると、あとですぐに開けます。';

  @override
  String readerPageShort(int page) {
    return '$pageページ';
  }

  @override
  String readerPageAbbreviated(int page) {
    return '$pageページ';
  }

  @override
  String readerDeleteBookmark(String title) {
    return '$titleを削除';
  }

  @override
  String get readerEditNote => 'メモを編集';

  @override
  String get readerAddNote => 'メモを追加';

  @override
  String get readerPageNoteTitle => 'ページのメモ';

  @override
  String get readerBookNoteTitle => '本のメモ';

  @override
  String get readerHighlightNoteTitle => 'ハイライトのメモ';

  @override
  String get readerNoteSave => '保存';

  @override
  String get readerNoteCancel => 'キャンセル';

  @override
  String readerBackToPage(int page) {
    return '$pageページに戻る';
  }

  @override
  String readerBackTo(String place) {
    return '$placeに戻る';
  }

  @override
  String get readerBackDismiss => 'ここにとどまる';

  @override
  String readerNotesCount(int count) {
    return 'メモ $count件';
  }

  @override
  String get readerNotesScope => '表示するメモ';

  @override
  String get readerNotesEmpty =>
      'まだメモはありません。テキストを選んでハイライトするか、このページにメモを追加してください。';

  @override
  String readerPageNumber(int page) {
    return '$pageページ';
  }

  @override
  String readerPageNoteAt(int page) {
    return 'ページのメモ · $pageページ';
  }

  @override
  String get readerNoteActions => 'メモの操作';

  @override
  String get readerDeleteNote => 'メモを削除';

  @override
  String get readerExportMarkdown => 'Markdownで書き出す';

  @override
  String get readerExportAnnotatedPdf => '注釈付きPDFを別名で保存';

  @override
  String get readerShareAnnotatedPdf => '注釈付きPDFのコピーを共有';

  @override
  String get readerPreparingAnnotatedPdf => 'PDFのコピーを準備しています…';

  @override
  String get readerAnnotatedPdfSaved => '注釈付きPDFを保存しました';

  @override
  String readerAnnotatedPdfSkipped(int count) {
    return 'PDFを保存しました。$count件の注釈は位置を特定できませんでした。';
  }

  @override
  String readerAnnotatedPdfShareSkipped(int count) {
    return '$count件の注釈はPDFのコピーに配置できませんでした。';
  }

  @override
  String get readerAnnotatedPdfFailed => '注釈付きPDFを書き出せませんでした。保護されたPDFは書き出せません。';

  @override
  String get readerContentsLoading => '目次を読み込んでいます…';

  @override
  String get readerContentsEmpty => 'この文書に章はありません';

  @override
  String get readerContentsUnavailable => '目次を表示できません';

  @override
  String get readerRetry => '再試行';

  @override
  String get readerReading => '表示';

  @override
  String get readerDecreaseFontSize => '文字を小さく';

  @override
  String get readerIncreaseFontSize => '文字を大きく';

  @override
  String readerFontSizeValue(int size) {
    return '${size}px';
  }

  @override
  String get readerLineSpacingLabel => '行間';

  @override
  String readerLineSpacingValue(String spacing) {
    return '$spacing×';
  }

  @override
  String get readerThemeCycle => '読書テーマ';

  @override
  String get readerThemeLight => '紙';

  @override
  String get readerThemeDark => '夜';

  @override
  String get readerThemeSepia => 'セピア';

  @override
  String get readerProgressTrack => '読書の進み具合';

  @override
  String get readerPageTheme => 'ページの色';

  @override
  String get readerPageTurn => 'ページ送り';

  @override
  String get readerFlip => 'めくる';

  @override
  String get readerSlide => 'スライド';

  @override
  String get readerPageTurnNone => 'なし';

  @override
  String get readerTextSize => '文字サイズ';

  @override
  String get readerTextSizeHint => 'ページは組み直されます。読んでいる場所はそのままです。';

  @override
  String get readerZoom => 'ズーム';

  @override
  String get readerZoomOut => '縮小';

  @override
  String get readerZoomIn => '拡大';

  @override
  String get readerFitWidth => '幅に合わせる';

  @override
  String get readerColumns => '段組み';

  @override
  String get readerColumnsSizeMaximum => '100% · 最大';

  @override
  String get readerFitPage => 'ページに合わせる';

  @override
  String get readerPages => 'ページ';

  @override
  String get readerPagesHint => '画面に余裕があるときは見開きで表示します。';

  @override
  String get readerOnePage => '単ページ';

  @override
  String get readerTwoPages => '見開き';

  @override
  String get readerDirection => '方向';

  @override
  String get readerLeftToRight => '左から右';

  @override
  String get readerRightToLeft => '右から左';

  @override
  String get readerScrolling => '読み方';

  @override
  String get readerTurnPages => 'ページめくり';

  @override
  String get readerScroll => 'スクロール';

  @override
  String get readerComicChoicesHint => 'このコミックに保存されます。';

  @override
  String get readerPageInputLabel => 'ページ';

  @override
  String readerPageOf(int total) {
    return '/ $total';
  }

  @override
  String readerPageInputInvalid(int total) {
    return '1～$totalのページを入力してください。';
  }

  @override
  String get readerGoToPage => 'ページへ移動';

  @override
  String get readerGoToChapter => '章へ移動';

  @override
  String get readerChapterInputLabel => '章';

  @override
  String readerChapterInputInvalid(int total) {
    return '1～$totalの章を入力してください。';
  }

  @override
  String get readerSearchAction => '検索';

  @override
  String get readerSearchPlaceholder => '文書内を検索...';

  @override
  String get readerNoResults => '結果なし';

  @override
  String readerSearchCount(int current, int total) {
    return '$current / $total';
  }

  @override
  String get readerPreviousResult => '前の結果';

  @override
  String get readerNextResult => '次の結果';

  @override
  String get readerCloseSearch => '検索を閉じる';

  @override
  String get readerSelectionActions => '選択操作';

  @override
  String get readerCopy => 'コピー';

  @override
  String get readerSelectionNote => 'メモ';

  @override
  String get readerHighlightYellow => '黄色でハイライト';

  @override
  String get readerHighlightGreen => '緑でハイライト';

  @override
  String get readerHighlightBlue => '青でハイライト';

  @override
  String get readerHighlightPink => 'ピンクでハイライト';

  @override
  String get readerHighlightPurple => '紫でハイライト';

  @override
  String get readerAnnotationRecovered => '復元';

  @override
  String get readerAnnotationAmbiguous => '候補が複数';

  @override
  String get readerAnnotationUnavailable => '利用不可';

  @override
  String get readerChangeColor => '色を変更';

  @override
  String get readerDeleteHighlight => 'ハイライトを削除';

  @override
  String get noticeReaderExportSucceeded => 'ブックマークをMarkdownとしてコピーしました';

  @override
  String get noticeReaderExportFailed => 'ブックマークを書き出せませんでした';

  @override
  String get shellPlacesLabel => '場所';

  @override
  String get shellPlaceLibrary => 'ライブラリ';

  @override
  String get shellPlaceNotes => 'ノート';

  @override
  String get shellPlaceBookmarks => 'ブックマーク';

  @override
  String get shellPlaceSearch => '検索';

  @override
  String get shellReadingNow => '読書中';

  @override
  String shellCloseBook(String title) {
    return '$titleを閉じる';
  }

  @override
  String get shellNotesEmptyHeading => 'ノートはまだありません';

  @override
  String get shellNotesEmptyBody =>
      '本の文章を選んでハイライトするか、ページにノートを追加してください。すべてのノートとハイライトがここに並びます。';

  @override
  String get shellNotesLoading => 'ノートを読み込んでいます…';

  @override
  String get shellNotesMore => 'さらに表示';

  @override
  String get shellSearchField => '本とノートを検索';

  @override
  String get shellSearchScope => '検索範囲';

  @override
  String get shellSearchThisBook => 'この本';

  @override
  String get shellSearchAllBooks => 'すべての本';

  @override
  String get shellSearchFilter => '検索対象';

  @override
  String get shellSearchEverything => 'すべて';

  @override
  String get shellSearchText => '本文';

  @override
  String get shellSearchNotes => 'ノート';

  @override
  String get shellSearchHint => '入力すると、本の本文とノートを検索します。';

  @override
  String get shellSearchSearching => '検索しています…';

  @override
  String get shellSearchClose => '検索を閉じる';

  @override
  String get shellSearchPartial => '長い本のため、冒頭の部分だけを検索しました。';

  @override
  String shellSearchNoMatches(String query) {
    return '「$query」に一致するものはありません';
  }

  @override
  String shellSearchNotesGroup(int count) {
    return 'ノート · $count';
  }

  @override
  String shellSearchMatches(int count) {
    return '$count件';
  }

  @override
  String shellSearchMoreMatches(int count) {
    return '$count件以上';
  }

  @override
  String get shellSearchBookFailed => 'この本を検索できませんでした。もう一度開いてお試しください。';

  @override
  String get shellBookmarksEmptyHeading => 'ブックマークはまだありません';

  @override
  String get shellBookmarksEmptyBody => 'リーダーのツールバーからページをブックマークすると、ここに表示されます。';

  @override
  String libraryBookCount(int count) {
    return '$count冊';
  }

  @override
  String libraryOpenCount(int count) {
    return '$count冊を読書中';
  }

  @override
  String get librarySortLabel => '並べ替え';

  @override
  String get librarySortRecent => '最近';

  @override
  String get librarySortTitle => 'タイトル';

  @override
  String get librarySortAuthor => '著者';

  @override
  String get libraryLayout => '表示';

  @override
  String get libraryLayoutGrid => 'グリッド';

  @override
  String get libraryLayoutList => 'リスト';

  @override
  String get libraryFoldedHeading => '表示できる本はありません';

  @override
  String get libraryFoldedBody =>
      'ここにある本はどれも、隠れた18歳以上向けの本を含むシリーズにあります。「シリーズをまとめる」をオフにすると表示されます。';

  @override
  String get libraryGroupSeries => 'シリーズをまとめる';

  @override
  String get libraryListTitle => 'タイトル';

  @override
  String get libraryListFormat => '形式';

  @override
  String get libraryListProgress => '進捗';

  @override
  String get libraryListLastRead => '最後に読んだ日';

  @override
  String get libraryListAdded => '追加日';

  @override
  String libraryListLastReadSemantics(String date) {
    return '最後に読んだ日 $date';
  }

  @override
  String libraryListAddedSemantics(String date) {
    return '追加日 $date';
  }

  @override
  String get cardOpenTag => '開いた本';

  @override
  String get filterNew => '新着';

  @override
  String get cardNewBadge => '新着';

  @override
  String cardNewCount(int count) {
    return '新着$count冊';
  }

  @override
  String newLineCount(int count) {
    return '新着$count冊';
  }

  @override
  String newLineMatching(int matching, int count) {
    return '該当$matching冊 · ライブラリの新着$count冊';
  }

  @override
  String newLineFrom(String source, String when) {
    return '$whenに$sourceから';
  }

  @override
  String newLineFromSource(String source) {
    return '$sourceから';
  }

  @override
  String newLineDayAt(String day, String times) {
    return '$day $times';
  }

  @override
  String newLineDayBetween(String day, String start, String end) {
    return '$day $start〜$end';
  }

  @override
  String newLineDaysBetween(String start, String end) {
    return '$start〜$end';
  }

  @override
  String get newLineToday => '今日';

  @override
  String get newLineYesterday => '昨日';

  @override
  String newLineOnDate(String date) {
    return '$date';
  }

  @override
  String newLineTimes(String times, String last) {
    return '$timesと$last';
  }

  @override
  String get newLineTimesSeparator => '、';

  @override
  String get markAllSeen => 'すべて確認済みにする';

  @override
  String shellOpenBooks(int count) {
    return '読書中の本 $count冊';
  }

  @override
  String get importChooseFiles => 'ファイルを選択';

  @override
  String get importChooseFilesHint => 'PDFまたはEPUBファイルを選択します（複数選択可）';

  @override
  String get importChooseFolder => 'フォルダをつなぐ';

  @override
  String get importChooseFolderHint =>
      '本はフォルダに置いたまま。新しい本も自動で本棚に並びます。Dropbox や iCloud Drive などの同期フォルダにも使えます。';

  @override
  String get importCopyFolder => '代わりに Shōsai にコピー';

  @override
  String get importCopyFolderHint => 'フォルダの本のコピーを Shōsai 内に保存します';

  @override
  String get importStorageHint => '本はそこに置いたまま。新しい本も自動で本棚に並びます';

  @override
  String get importReviewBooks => '追加する本を確認';

  @override
  String get importReviewFolder => '追加するフォルダを確認';

  @override
  String get importBooksType => '本';

  @override
  String get importAction => '追加';

  @override
  String get importManagedCopy => 'アプリ内にコピーを保存';

  @override
  String get importHandedCopy => 'コピーを保存';

  @override
  String get importPickedCopyHint => '選択した本のコピーをShōsai内に保存します。';

  @override
  String get importHandedCopyHint => '選択した本のコピーを新しい本の保存先に保存します。';

  @override
  String get importPrivateCopyHint => '読書用のコピーをShōsai内に保存します。';

  @override
  String get importLinkedCopyHint => '本を選択した場所に残します。';

  @override
  String importStatusImported(int count) {
    return '$count冊を追加しました。';
  }

  @override
  String importStatusFailed(int count) {
    return '$count件を追加できませんでした。';
  }

  @override
  String get importDetailsUnavailable => '追加した本の一部の詳細を読み込めませんでした。';

  @override
  String get importUnsupported => 'このファイル形式には対応していません。';

  @override
  String get importNotFound => '選択したファイルが見つかりませんでした。';

  @override
  String get importTooLarge => '選択した本は対応するサイズの上限を超えています。';

  @override
  String get importFailed => '選択した本を追加できませんでした。';

  @override
  String get importOperationFailed => '操作を完了できませんでした。';

  @override
  String get importProviderUnavailable => '書類プロバイダを利用できません。';

  @override
  String get importProviderBusy => '書類プロバイダは使用中です。もう一度お試しください。';

  @override
  String get importPermissionDenied => '選択した書類の読み取りが許可されませんでした。';

  @override
  String get importSelectionTooLarge => '選択した書類の数またはサイズが追加の上限を超えています。';

  @override
  String get importReadFailed => '選択した書類を読み取れませんでした。';

  @override
  String get importCancelled => '追加をキャンセルしました。';

  @override
  String get importInvalidRequest => '書類プロバイダへの要求は無効になりました。';

  @override
  String get libraryBookUnavailable => '利用できません';

  @override
  String get libraryLocations => '接続';

  @override
  String get locationSourceFolder => '読み込み元フォルダ';

  @override
  String get locationConfirmSource => '本を探すフォルダを選び、「このフォルダを使用」で接続を保存します。';

  @override
  String get locationMyDrive => 'マイドライブ';

  @override
  String get locationDropboxAppFolder => 'Dropbox アプリ専用フォルダ';

  @override
  String get locationSourceDescription =>
      'このフォルダとサブフォルダ内の EPUB と PDF がライブラリに自動で表示されます。ファイルは開くとき、または端末に保存するときだけ取得します。';

  @override
  String get locationChooseFolder => '読み込み元フォルダを変更';

  @override
  String get locationUseFolder => 'このフォルダを使用';

  @override
  String get locationAddGoogleDrive => 'Google Drive を接続';

  @override
  String get locationReconnect => '再接続';

  @override
  String get locationReconnectDescription =>
      '同じアカウントで再度ログインしてください。読み込み元フォルダ、本、ノート、しおりはそのまま残ります。';

  @override
  String get locationCheckBooks => '本へのアクセスを確認';

  @override
  String get locationCheckBooksDescription =>
      'アクセスできない本のリンクをオンラインで確認し、本の内容全体を読み込みます。保存済みの本、ノート、しおりはそのまま残ります。';

  @override
  String get locationCheckBooksEmpty => '確認が必要な本のリンクはありません。';

  @override
  String locationCheckBooksResult(int verified, int unavailable) {
    return '確認済み：$verified・アクセス不可：$unavailable';
  }

  @override
  String get locationGoogleDriveRegistrationRequired =>
      'このビルドでは Google Drive が設定されていません。アプリの配布元による Google OAuth の設定が必要です。';

  @override
  String locationGoogleDriveTokenRejected(String error) {
    return 'Google がトークン交換を拒否しました（$error）。接続は保存されていません。OAuth の登録設定を確認し、もう一度お試しください。';
  }

  @override
  String get locationGoogleDrivePermissionsIncomplete =>
      'Google から継続的な Drive アクセス権限を取得できませんでした。接続は保存されていません。再試行し、Drive へのアクセスを許可してください。';

  @override
  String get locationGoogleDriveCredentialStorageFailed =>
      'Google の認証は完了しましたが、端末の資格情報ストアに保存できませんでした。キーリングのロックを解除して再試行してください。接続は保存されていません。';

  @override
  String get dropboxConnect => 'Dropbox を接続';

  @override
  String get dropboxCodeDescription =>
      'ブラウザでアクセスを許可し、Dropbox の認証コードをここに貼り付けてください。Dropbox の Apps 内にあるこのアプリ専用フォルダに本を追加してください。続いて、そのフォルダかサブフォルダを確定してから接続を保存します。本は開くとき、または端末に保存するときだけ取得します。';

  @override
  String get dropboxAuthorizationCode => '認証コード';

  @override
  String get dropboxRegistrationRequired =>
      'このビルドでは Dropbox が設定されていません。登録済みの Dropbox アプリキーが必要です。端末のフォルダは引き続き利用できます。';

  @override
  String get locationClose => '閉じる';

  @override
  String get locationCancel => 'キャンセル';

  @override
  String get locationLoading => 'フォルダを読み込み中';

  @override
  String get locationOffline => 'この保存場所はオフラインです。接続後にもう一度お試しください。';

  @override
  String get locationRevoked => 'フォルダへのアクセスが取り消されました。再接続してください。ノートは残っています。';

  @override
  String get locationMissing => 'フォルダまたは本が見つかりません。ノートは残っています。';

  @override
  String get locationFailed => 'フォルダにアクセスできません。権限と接続を確認して、もう一度お試しください。';

  @override
  String locationScanWarning(String source) {
    return '「$source」を更新できませんでした。接続と権限を確認するか、設定でより小さい読み込み元フォルダを選択して、再試行してください。他の本は引き続き利用できます。';
  }

  @override
  String locationReconnectWarning(String source) {
    return 'アクセスを復元するには「$source」を再接続してください。本、ノート、しおりはそのまま残っています。';
  }

  @override
  String get locationBack => '戻る';

  @override
  String get locationNoFolders =>
      '端末のフォルダ、またはシステムのファイルプロバイダが提供するフォルダを接続してください。';

  @override
  String get locationNextPage => '次のページ';

  @override
  String get locationNoFoldersMobile =>
      'Dropbox または Google Drive をつなぐと、そこにある本を読めます。';

  @override
  String get locationFolderNotRead => 'スマートフォンとタブレットではフォルダを読み込みません';

  @override
  String get shellSwitcherDone => '完了';

  @override
  String get readerReference => '参照';

  @override
  String get readerReferenceClose => '閉じる';

  @override
  String get readerReferenceGoTo => '移動';

  @override
  String readerReferencePage(int page) {
    return '$pageページ';
  }

  @override
  String get readerReferenceNoPreview =>
      'プレビューできるテキストがありません。ページに移動して参照を確認できます。';

  @override
  String get cardKeepOnDevice => 'この端末に保存';

  @override
  String get cardStopKeeping => 'この端末への保存を解除';

  @override
  String get readerProgressLabel => '進捗';

  @override
  String get readerProgressPage => 'ページ';

  @override
  String get readerProgressPercent => '割合';

  @override
  String get readerProgressOff => '非表示';

  @override
  String readerQuietPageOf(int page, int total) {
    return '$total ページ中 $page ページ';
  }

  @override
  String readerQuietPagesOf(int first, int last, int total) {
    return '$total ページ中 $first～$last ページ';
  }

  @override
  String get readerControls => 'メニュー';

  @override
  String get readerZonesTitle => 'ページのめくり方';

  @override
  String get readerZonesInstruction =>
      '左右をタップでページ、中央でメニュー\nスワイプでもめくれます。タップして始める。';

  @override
  String get readerZonesLeftward =>
      'この本は左へめくります。\n左右をタップでページ、中央でメニュー。スワイプでもめくれます。タップして始める。';

  @override
  String get settingsContinuousReading => '連続スクロール';

  @override
  String get settingsContinuousReadingHint =>
      '横書きの本とPDFの段組みをスクロールします。縦書きの本はページ単位で表示します。';

  @override
  String get settingsComicDirectionHint =>
      'マンガ指定のないコミックに使います。マンガは常に右から左で開き、コミックごとに選んだ方向はそのコミックに保存されます。';

  @override
  String get settingsPdfZoom => 'PDF のズーム';

  @override
  String get settingsPdfAutomatic => '自動';

  @override
  String settingsCustomZoom(int percentage) {
    return '$percentage%（カスタム）';
  }

  @override
  String get libraryDeleteManagedTitle => 'アプリ内のコピーも削除しますか？';

  @override
  String libraryDeleteManagedBody(String title) {
    return '「$title」をライブラリから削除し、アプリ内に保存したファイルも削除します。';
  }

  @override
  String get libraryDeleteManagedAction => '本とコピーを削除';

  @override
  String get readerAssociateTitle => 'ハイライトを引き継ぎますか？';

  @override
  String get readerAssociateAction => '引き継ぐ';

  @override
  String get readerAssociateBody =>
      'このファイルで置き換える旧版を選択してください。旧版のメモとハイライトをこの版でも共有します。位置を復元できないハイライトには、候補が複数あるか、利用できないことを表示します。';

  @override
  String readerSavedHighlights(int count) {
    return '保存済みハイライト $count件';
  }

  @override
  String get readerAssociatePrevious => '前へ';

  @override
  String get readerAssociateNext => '次へ';

  @override
  String get readerAssociateHighlights => '旧版のハイライトを引き継ぐ…';

  @override
  String get readerRetryHighlights => 'ハイライトを再読み込み';

  @override
  String get readerRetryNotes => 'ノートを再読み込み';

  @override
  String get readerUntitledDocument => '無題の文書';

  @override
  String get readerContentUnavailable => '文書の内容を表示できません';

  @override
  String readerDocumentText(String text) {
    return '文書の本文：$text';
  }

  @override
  String get readerSelectTextHint => '本文を選択し、選択した文章の操作を表示します。';

  @override
  String get readerDocumentPath => '文書のパス';

  @override
  String get readerDocumentPathHint => '/path/to/book.pdf';

  @override
  String get readerOpenDocument => '文書を開く';

  @override
  String get readerEnterDocumentPath => '開く文書のローカルパスを入力してください。';

  @override
  String get readerSelectionIdle => '文章は選択されていません';

  @override
  String get readerSelectionSelecting => '文章を選択中';

  @override
  String readerSelectionSelectingText(String text) {
    return '選択中の文章：$text';
  }

  @override
  String get readerSelectionReady => '文章の選択が完了しました';

  @override
  String readerSelectionSelectedText(String text) {
    return '選択した文章：$text';
  }

  @override
  String get readerSelectionSaving => '選択した文章を保存中';

  @override
  String get readerNotePlaceMissing => 'この版にはメモの位置が見つかりません。';

  @override
  String readerNotePlaceFailed(String error) {
    return 'メモの位置を特定できませんでした。$error';
  }

  @override
  String readerBookmarksNotSaved(String error) {
    return 'ブックマークの変更を保存できませんでした。$error';
  }

  @override
  String readerNotesNotSaved(String error) {
    return 'メモの変更を保存できませんでした。$error';
  }

  @override
  String readerNotesUnavailable(String error) {
    return 'メモを読み込めません。$error';
  }

  @override
  String readerPositionNotSaved(String error) {
    return '読んでいる位置を保存できませんでした。$error';
  }

  @override
  String readerPositionNotRestored(String error) {
    return '読んでいた位置を復元できませんでした。$error';
  }

  @override
  String readerBookmarksUnavailable(String error) {
    return 'ブックマークを読み込めません。$error';
  }

  @override
  String readerLayoutFailed(String error) {
    return 'ページを組み直せませんでした。$error';
  }

  @override
  String readerHighlightsNotSaved(String error) {
    return 'ハイライトの変更を保存できませんでした。$error';
  }

  @override
  String readerEarlierHighlightNotSaved(String error) {
    return '直前のハイライトを保存できませんでした。$error';
  }

  @override
  String readerAssociationNotSaved(String error) {
    return 'ハイライトの引き継ぎを保存できませんでした。$error';
  }

  @override
  String readerAssociationLoadFailed(String error) {
    return '引き継ぎは保存しましたが、ハイライトを読み込めませんでした。$error';
  }

  @override
  String readerSelectionUnavailable(String error) {
    return '文章を選択できません。$error';
  }

  @override
  String readerSelectionActionFailed(String error) {
    return '選択した文章の操作を完了できませんでした。$error';
  }

  @override
  String readerHighlightActionFailed(String error) {
    return 'ハイライトの操作を完了できませんでした。$error';
  }

  @override
  String readerHighlightsUnavailable(String error) {
    return 'ハイライトを読み込めません。$error';
  }

  @override
  String get readerNoteSelectionChanged =>
      '選択範囲またはページの配置が変わったため、メモを保存できませんでした。もう一度お試しください。';

  @override
  String get readerNoteLayoutChanged =>
      'ページの配置が変わったため、メモを保存できませんでした。もう一度お試しください。';

  @override
  String get readerFinishHighlightChange => 'ハイライトの変更が完了してから、もう一度メモを保存してください。';

  @override
  String get readerNoteInterrupted => 'アプリが中断されたため、メモを保存できませんでした。もう一度お試しください。';

  @override
  String get readerBookmarksStillSaving =>
      'ブックマークの変更を保存中です。少し待ってから、もう一度開いてください。';

  @override
  String get readerNotesStillSaving => 'メモの変更を保存中です。少し待ってから、もう一度開いてください。';

  @override
  String get readerNoHighlightsToAssociate => '引き継げるハイライトはありません。';

  @override
  String readerChapterTextLimit(int chapter, int limit) {
    return '第$chapter章は段落の文字数が$limit字を超えているため、表示できません。目次から別の章を選んでください。';
  }

  @override
  String readerChapterNodeLimit(int chapter, int limit) {
    return '第$chapter章はリスト・表・節のいずれかに$limit個を超える要素があるため、表示できません。目次から別の章を選んでください。';
  }

  @override
  String get errorCancelled => '操作をキャンセルしました。';

  @override
  String get errorNotFound => 'ファイルが見つかりません。保存場所を確認して、もう一度お試しください。';

  @override
  String get errorInaccessible => 'ファイルにアクセスできません。権限と接続を確認して、もう一度お試しください。';

  @override
  String get errorInvalidRequest => 'この操作は無効になりました。本を開き直して、もう一度お試しください。';

  @override
  String get errorMalformed => '本を読み取れません。別のコピーでお試しください。';

  @override
  String get errorBackendUnavailable => '文書エンジンを利用できません。アプリを再起動して、もう一度お試しください。';

  @override
  String get errorRenderFailed => 'ページを表示できません。本を開き直して、もう一度お試しください。';

  @override
  String get errorLocationOffline => '本の保存場所はオフラインです。接続後にもう一度お試しください。';

  @override
  String get errorLocationRevoked => '本の保存場所にアクセスできません。フォルダを再接続すると読めます。';

  @override
  String get errorLocationMissing => '本が保存場所に見つかりません。ノートは残っています。';

  @override
  String get shellSearchFailed => '検索を完了できませんでした。もう一度お試しください。';

  @override
  String get shellNotesFailed => 'ノートを読み込めませんでした。もう一度お試しください。';

  @override
  String get locationAuthorizationReturned =>
      '認証結果を受け取りました。Shōsai に戻り、接続が完了したか確認してください。このタブは閉じてかまいません。';

  @override
  String get editionReadAs => '読む形式を選ぶ…';

  @override
  String get editionPickerExplanation =>
      'この版のファイルを選んでください。選択は保存され、読書位置はファイルごとに保持されます。';

  @override
  String get editionLastUsed => '前回使用';

  @override
  String get readerAnnotationOtherFile => 'このファイルでは位置を特定できません';

  @override
  String get readerAnnotationOpenOriginal => '元のファイルを開く';

  @override
  String get readerAnnotationIncomplete => '照合を完了できませんでした。元の位置は保持されています';

  @override
  String get editionOnDevice => 'このデバイス内';

  @override
  String get editionFileActions => 'ファイルの操作';

  @override
  String get editionSeparate => 'グループから分離';

  @override
  String get editionGroupWith => '別の本とまとめる…';

  @override
  String get editionGroupExplanation =>
      '同じ版の本を選んでください。ノートは共有されますが、元のファイルと読書位置は別々に保持されます。後から分離できます。';

  @override
  String get editionPossibleMatches => '同じ本の候補';

  @override
  String editionReviewMatches(int count) {
    return '同じ本の候補を確認（$count件）';
  }

  @override
  String get editionMatchExplanation =>
      '同じ版の可能性がある本です。まとめるとノートが共有されるため、ファイルを確認してください。元のファイルと読書位置は別々に保持され、後から分離できます。';

  @override
  String get editionMatchTitle => 'タイトルが一致';

  @override
  String get editionMatchFilename => 'ファイル名が一致';

  @override
  String get editionMatchFolder => '本のフォルダが一致';

  @override
  String get editionMatchIsbn => 'ISBN が一致';

  @override
  String get editionMatchConflict => 'タイトルまたは著者が異なります。版を確認してください';

  @override
  String get editionSourceChanged =>
      '一覧の取得後にファイルが変更されました。ライブラリを更新して、もう一度お試しください。';

  @override
  String get editionAddedSeparately =>
      '確認したファイルがこのグループの本か判断できなかったため、別の本として追加しました。元のファイルとノートは変更されていません。';

  @override
  String get bookLocked => 'ロック中';

  @override
  String get bookLockedTitle => 'この本はロックされています';

  @override
  String get bookDrmProtected =>
      'この本は DRM で保護されているか、暗号化されているため、Shōsai では開けません。';

  @override
  String get pdfUnlockTitle => 'PDF のロックを解除';

  @override
  String get pdfPasswordRequired =>
      'この PDF はパスワードで保護されています。開くにはパスワードを入力してください。';

  @override
  String get pdfPasswordLabel => 'パスワード';

  @override
  String get pdfPasswordSavedHint => 'パスワードはこの端末に安全に保存されます。';

  @override
  String get pdfPasswordIncorrect => 'パスワードが違います。もう一度お試しください。';

  @override
  String get pdfPasswordSaveFailed =>
      'パスワードを安全に保存できません。この端末のパスワード保管機能を確認して、もう一度お試しください。';

  @override
  String get pdfPasswordShow => 'パスワードを表示';

  @override
  String get pdfPasswordHide => 'パスワードを隠す';

  @override
  String get pdfUnlockAction => 'PDF を開く';

  @override
  String get catalogSearchPlaceholder => '本、ノート、無料の本を検索';

  @override
  String get catalogClearSearch => '検索を消去';

  @override
  String get catalogAll => 'すべて';

  @override
  String get catalogYourBooks => '自分の本';

  @override
  String get catalogYourNotes => '自分のノート';

  @override
  String get catalogFreeBooks => '無料の本';

  @override
  String get catalogAuthors => '著者';

  @override
  String get catalogLayout => '無料の本の表示';

  @override
  String get catalogLayoutGrid => 'グリッド';

  @override
  String get catalogLayoutList => 'リスト';

  @override
  String get catalogBrowse => '無料の本を探す';

  @override
  String get catalogRecentSearches => '最近の検索';

  @override
  String catalogFromSources(String sources) {
    return '提供元：$sources';
  }

  @override
  String get catalogLanguage => '言語';

  @override
  String get catalogSource => '提供元';

  @override
  String get catalogUpdating => '無料の本のカタログを更新中…検索は続けられます。';

  @override
  String get catalogOffline => 'カタログを更新できませんでした。保存済みのカタログがあれば、オフラインでも使えます。';

  @override
  String get catalogReadFailed => 'カタログを読み込めませんでした。検索を開き直してお試しください。';

  @override
  String get catalogFirstDownload =>
      'この端末で無料の本を探すには、インターネットに接続してカタログを取得してください。';

  @override
  String get catalogShowMore => 'さらに表示';

  @override
  String catalogBookCount(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$countString冊';
  }

  @override
  String get catalogChooseEdition => '版を選ぶ';

  @override
  String catalogKilobytes(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$countString KB';
  }

  @override
  String catalogMegabytes(double count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPatternDigits(
          locale: localeName,
          decimalDigits: 1,
        );
    final String countString = countNumberFormat.format(count);

    return '$countString MB';
  }

  @override
  String get catalogEdition => '版';

  @override
  String catalogLanguageName(String code) {
    String _temp0 = intl.Intl.selectLogic(code, {
      'en': '英語',
      'fr': 'フランス語',
      'de': 'ドイツ語',
      'fi': 'フィンランド語',
      'nl': 'オランダ語',
      'it': 'イタリア語',
      'es': 'スペイン語',
      'pt': 'ポルトガル語',
      'la': 'ラテン語',
      'el': 'ギリシャ語',
      'sv': 'スウェーデン語',
      'da': 'デンマーク語',
      'eo': 'エスペラント',
      'hu': 'ハンガリー語',
      'ru': 'ロシア語',
      'pl': 'ポーランド語',
      'zh': '中国語',
      'ja': '日本語',
      'other': '$code',
    });
    return '$_temp0';
  }

  @override
  String catalogReadingEase(int score) {
    return '読みやすさ $score';
  }

  @override
  String catalogYearBce(int year) {
    return '紀元前$year年';
  }

  @override
  String catalogMoreSubjects(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '他$countString件';
  }

  @override
  String get catalogShowAllSubjects => 'すべての件名を表示';

  @override
  String get catalogAboutBook => 'この本について';

  @override
  String get catalogGenre => 'ジャンル';

  @override
  String get catalogForm => '形式';

  @override
  String get catalogAudience => '対象';

  @override
  String get catalogFilters => '絞り込み';

  @override
  String catalogFiltersApplied(int count) {
    return '絞り込み（$count件適用中）';
  }

  @override
  String get catalogShow => '表示';

  @override
  String get catalogFor => '対象';

  @override
  String get catalogClearFilters => 'すべて解除';

  @override
  String get catalogFiction => 'フィクション';

  @override
  String get catalogForms => '形式';

  @override
  String get catalogNonfiction => 'ノンフィクション';

  @override
  String get catalogCloseFilters => '絞り込みを閉じる';

  @override
  String catalogShowResults(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$countString件を表示';
  }

  @override
  String get catalogShowAllResults => '結果を表示';

  @override
  String catalogRemoveFilter(String filter) {
    return '$filterを解除';
  }

  @override
  String get catalogSeries => 'シリーズ';

  @override
  String catalogSeriesPosition(String series, int position) {
    return '$series $position⁠冊目';
  }

  @override
  String get catalogLength => '分量';

  @override
  String catalogWordCount(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$countString語';
  }

  @override
  String get catalogReleased => '公開日';

  @override
  String catalogReleasedOn(DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMMMMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return '$dateString';
  }

  @override
  String catalogReleasedBy(DateTime date, String source) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMMMMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return '$dateString（$source）';
  }

  @override
  String catalogMoreByAuthor(String author) {
    return '$authorの他の作品';
  }

  @override
  String catalogAllByAuthor(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'すべて（$countString）';
  }

  @override
  String get catalogViewSource => '提供元で確認';

  @override
  String catalogSupportSource(String project) {
    return '$projectを支援';
  }

  @override
  String get catalogLinkFailed => '提供元を開けませんでした。もう一度お試しください。';

  @override
  String get catalogSaveTo => '保存先';

  @override
  String get catalogPrivateLibrary => 'この端末のプライベートライブラリ';

  @override
  String get catalogAdd => 'ライブラリに追加';

  @override
  String get catalogAdding => 'ダウンロードして追加中…';

  @override
  String get catalogCancelling => 'キャンセル中…';

  @override
  String get catalogCancelled => 'ダウンロードをキャンセルしました。';

  @override
  String get catalogAddFailed => '本を追加できませんでした。接続と保存先を確認して、もう一度お試しください。';

  @override
  String get catalogLocationChanged => '保存先が変更されました。追加する前に保存先をもう一度選んでください。';

  @override
  String get catalogLocationsFailed => '保存先を読み込めませんでした。';

  @override
  String get catalogLocationsLoading => '保存先を読み込み中…';

  @override
  String get catalogAdded => 'ライブラリに追加しました';

  @override
  String get catalogAlreadyAdded => 'ライブラリに追加済みです';

  @override
  String get catalogRead => '読む';

  @override
  String get catalogBackToSearch => '検索に戻る';

  @override
  String editionLocations(int count) {
    return '$countか所';
  }

  @override
  String get settingsSections => '設定の項目';

  @override
  String get settingsSourcesTab => '本の場所';

  @override
  String get settingsReadingTab => '読書';

  @override
  String get settingsPdfComicsTab => 'PDF とコミック';

  @override
  String get settingsSourcesIntro => 'これらのフォルダにある本が本棚に表示されます。';

  @override
  String get settingsReadingIntro => 'すべての本はこの設定で開きます。リーダーの Aa でも変更できます。';

  @override
  String get settingsStorageTab => 'ストレージ';

  @override
  String get settingsDataTab => 'ユーザーデータ';

  @override
  String get settingsExportData => 'データを書き出す';

  @override
  String get settingsExportDataHint =>
      'ライブラリの情報、コレクション、しおり、ノート、読書位置、リーダー設定を JSON ファイルに保存します。本のファイルと接続情報は含まれません。';

  @override
  String get settingsExportDataButton => '書き出す';

  @override
  String get settingsExportDataSaving => '書き出し中…';

  @override
  String get settingsExportDataSaved => 'データを保存しました。';

  @override
  String get settingsExportDataFailed => 'データを保存できませんでした。もう一度お試しください。';

  @override
  String get settingsStorageIntro =>
      '本の場所から開いた本はこの端末にダウンロードされ、コピーが端末にある間はダウンロードせずに開けます。';

  @override
  String get settingsContentTab => 'コンテンツ';

  @override
  String get settingsContentIntro => '18歳以上向けの無料の本は、設定を変えるまで表示されません。';

  @override
  String get settingsShowAdult => '18歳以上向けの無料の本を表示';

  @override
  String get settingsShowAdultHint => '18歳以上向けの無料の本を検索に表示し、絞り込みにも使えるようにします。';

  @override
  String get settingsHideAdult => 'ライブラリの18歳以上向けの本を隠す';

  @override
  String get settingsHideAdultHint => 'ファイルに18歳以上向けと記された自分の本を、本棚に表示しません。';

  @override
  String get adultConfirmTitle => '18歳以上ですか？';

  @override
  String get adultConfirmBody => 'これらの無料の本は18歳以上向けです。設定からいつでも非表示に戻せます。';

  @override
  String get adultConfirmAction => '18歳以上です';

  @override
  String get storageDownloadLimit => '自動ダウンロードの上限';

  @override
  String storageDownloadLimitHint(String used) {
    return '$used 使用中。「この端末に保存」した本と、Shōsai に取り込んだ本はこの上限に含まれません。';
  }

  @override
  String get storageRemoveUnread => '30日間読んでいないダウンロードを削除';

  @override
  String get storageRemoveUnreadHint =>
      '削除した本は次に開くときにもう一度ダウンロードされるため、インターネット接続が必要です。ノートと読んでいた位置は残ります。「この端末に保存」した本は削除されません。';

  @override
  String get storageFailed => 'ストレージの設定を読み込めないか、保存できませんでした。';

  @override
  String storageMegabytes(String size) {
    return '$size MB';
  }

  @override
  String storageGigabytes(String size) {
    return '$size GB';
  }

  @override
  String get settingsTextSizeHint => 'EPUB の本はこのサイズで開きます。';

  @override
  String get settingsComicsRead => 'コミックを読む方向';

  @override
  String get settingsAddSource => '本の場所を追加';

  @override
  String get settingsAddDropboxHint => '「アプリ」内の専用フォルダにある本';

  @override
  String get settingsAddGoogleDriveHint => 'マイドライブのフォルダを選びます';

  @override
  String get settingsAddFolder => 'このコンピュータのフォルダ';

  @override
  String get settingsAddFolderHint => '本は元の場所のまま読み込みます。同期フォルダも使えます。';

  @override
  String get sourceStatusConnected => '接続済み';

  @override
  String get sourceStatusReconnect => '再接続が必要です';

  @override
  String get sourceStatusUnreachable => '更新できませんでした';

  @override
  String sourceRevokedTitle(String source) {
    return '$source へのアクセスが止まりました';
  }

  @override
  String get sourceChange => '変更';

  @override
  String get sourceBookAccess => '本へのアクセス';

  @override
  String get sourceSignIn => 'ログイン';

  @override
  String sourceDisconnect(String source) {
    return '$source との接続を解除';
  }

  @override
  String sourceDisconnectAccountHint(String source) {
    return 'この端末から、この $source 接続のログイン情報を削除します。この接続の本のうち、まだ開いたりライブラリに追加したりしていないものは、ライブラリに表示されなくなります。開いた本や追加した本はノートやしおりと一緒に残りますが、この接続からしか開けない本は、「この端末に保存」したものを除き、もう一度接続するまで開けなくなります。$source 内のファイルは削除されません。';
  }

  @override
  String get sourceDisconnectFolderHint =>
      'このフォルダを読み込まなくなります。このフォルダの本のうち、まだ開いたりライブラリに追加したりしていないものは、ライブラリに表示されなくなります。開いた本や追加した本はノートやしおりと一緒に残りますが、このフォルダからしか開けない本は、「この端末に保存」したものを除き、フォルダをもう一度追加するまで開けなくなります。フォルダ内のファイルは削除されません。';

  @override
  String sourceDisconnectConfirm(String source) {
    return '$source との接続を解除しますか？';
  }

  @override
  String get sourceDisconnectAction => '接続を解除';

  @override
  String get sourceChooseFolder => '読み込み元フォルダを選択';

  @override
  String get settingsReadingPage => 'ページ';

  @override
  String get settingsReadingTurning => 'ページめくり';

  @override
  String get sourceDropbox => 'Dropbox';

  @override
  String get sourceGoogleDrive => 'Google ドライブ';

  @override
  String get readerDecreaseLineSpacing => '行間を狭くする';

  @override
  String get readerIncreaseLineSpacing => '行間を広くする';

  @override
  String get sourceReconnectFolderHint =>
      'このフォルダを読み込めなくなりました。接続を解除してから「本の場所を追加」でフォルダをもう一度追加してください。ノートとブックマークはライブラリに残ります。';

  @override
  String get sourceReconnectDropboxHint =>
      'このバージョンの Shōsai では、この本の場所に再接続できません。このフォルダを引き続き読むには、この本の場所を残したまま、接続した Shōsai のバージョンで再ログインをお試しください。このバージョンで Dropbox を追加できる場合も、追加すると別のアプリフォルダが接続されることがあります。ノートとブックマークはライブラリに残ります。';

  @override
  String sourceCleanupFailed(String source) {
    return '$source との接続は解除されましたが、この端末からログイン情報を削除できませんでした。';
  }

  @override
  String get sourceName => '名前';

  @override
  String get sourceNameHint => '本の場所を見分けるための名前です。この端末に保存されます。';

  @override
  String get sourceNameSave => '保存';

  @override
  String get sourceTypeDropbox => 'Dropbox';

  @override
  String get sourceTypeGoogleDrive => 'Google Drive';

  @override
  String get sourceTypeFolder => 'フォルダ';
}
