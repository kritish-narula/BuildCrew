# UIX changes (branch agent-uix)

Structure (verbatim moves, privates made public only where the new file needs them)
- mobile/lib/features/customer/customer_job_parts/warranty_card.dart (new): `_WarrantyCard`/`_WarrantySheet` moved out of customer_job.dart; `_WarrantyCard` is now public `WarrantyCard`. customer_job.dart: import added, one call site renamed, ~140 lines removed.
- mobile/lib/features/customer/post_job_parts/post_job_widgets.dart (new): `_JobOption`->`JobOption`, `_Stepper`->`CountStepper`, `_WorkCardEditor`->`WorkCardEditor` moved out of post_job.dart (import `post_job.dart show WorkDraft, minPhotos, minDescription`). post_job.dart: import added, unused photo_pick import removed, 5 call sites renamed.

Shared widget
- mobile/lib/widgets/common.dart: added `RemoveBadge` (round x on photo thumbnails, 48dp tap area, "Remove photo" semantics). Used in completion_ui.dart (PhotoPickerRow), edit_job.dart (_thumb), post_job_widgets.dart.

Accessibility / UI
- Tooltips (screen-reader labels) on stepper +/- and remove-work buttons (post_job_widgets.dart) and chat send button (chat.dart).
- Loading: spinners replaced by `SkeletonList` in notifications.dart, worker/job_detail.dart, worker/assignment_screen.dart.
- Text sizes: timestamps/status text 11-12 -> 13 in chat.dart and notifications.dart; "add photo" label 10 -> 12 in completion_ui.dart; chat "Not sent" text wrapped in Flexible so it cannot overflow at 1.5x scale.

Strings: mobile/lib/l10n/fragments/uix.json (new; keys uixIncrease, uixDecrease, uixRemoveWork, uixSendMessage, uixRemovePhoto); merge_fragments.py run, all app_*.arb updated.

Tests: none changed (grepped test/ for every touched symbol/icon/text: no references to the renamed privates).
Not touched: the files on the forbidden list, backend/, admin/.
