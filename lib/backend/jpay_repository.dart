import 'dart:typed_data';

import 'backend_models.dart';

abstract class JpayRepository {
  Stream<List<GroupRecord>> watchGroups();

  Stream<List<GroupFriendRecord>> watchFriends(String groupId);

  Stream<List<ExpenseRecord>> watchExpenses(String groupId);

  Stream<List<ExpenseCategoryRecord>> watchExpenseCategories();

  Stream<List<ExpenseAttachmentRecord>> watchExpenseAttachments(
    String expenseId,
  );

  Stream<List<ExpenseShareRecord>> watchExpenseShares(String expenseId);

  Stream<List<ExpenseShareRecord>> watchAllExpenseShares();

  Future<String> createGroup(String name);

  Future<void> renameGroup(String groupId, String name);

  Future<void> deleteGroup(String groupId);

  Future<GroupFriendRecord> addFriend(String groupId, String name);

  Future<void> removeFriend(String friendId);

  Future<String> createExpense(String groupId, ExpenseDraft expense);

  Future<void> updateExpense(String expenseId, ExpenseDraft expense);

  Future<ExpenseCategoryRecord> createExpenseCategory(String name);

  Future<List<ExpenseRecord>> searchExpenses(
    String groupId,
    ExpenseQuery query,
  );

  Future<String> uploadExpenseProof({
    required String expenseId,
    required String attachmentId,
    required String extension,
    required String mimeType,
    required Uint8List bytes,
  });

  Future<String> createExpenseProofUrl(String path);

  Future<void> deleteExpenseProofs(List<String> paths);

  Future<bool> markExpenseSharePaid(String shareId);

  Future<double> markFriendSharesPaid(String groupId, String friendName);

  Future<bool> deleteExpense(String expenseId);

  Future<ProfileRecord> getProfile();

  Future<void> updateProfile({required String displayName, String? photoPath});

  Future<String> uploadProfilePicture(Uint8List bytes);

  Future<String?> createProfilePictureUrl(String? path);

  Future<void> setCirclePhoto(String groupId, String? photoPath) =>
      throw UnimplementedError();

  Future<String?> createCirclePhotoUrl(String groupId) async => null;
}

/// A repository that caches lists can be told they are out of date, e.g.
/// on pull-to-refresh, so the next read goes to the server.
abstract interface class CachedRepository {
  void invalidateCache();
}

extension JpayRepositoryRefresh on JpayRepository {
  void refreshCache() {
    final repository = this;
    if (repository is CachedRepository) {
      (repository as CachedRepository).invalidateCache();
    }
  }
}

abstract interface class GroupScopedExpenseShares {
  Stream<List<ExpenseShareRecord>> watchGroupExpenseShares(String groupId);
}

extension JpayGroupExpenseShares on JpayRepository {
  Stream<List<ExpenseShareRecord>> watchSharesForGroup(String groupId) {
    final repository = this;
    if (repository is GroupScopedExpenseShares) {
      return (repository as GroupScopedExpenseShares).watchGroupExpenseShares(
        groupId,
      );
    }
    return watchAllExpenseShares();
  }
}
