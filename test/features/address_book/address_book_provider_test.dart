import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads contacts sorted by network and creation time', () async {
    final repo = _FakeAddressBookRepository([
      _contact(
        id: 'sol-2',
        label: 'Sol 2',
        network: AddressBookNetwork.solana,
        createdAtMs: 20,
      ),
      _contact(
        id: 'zec-1',
        label: 'Zec 1',
        network: AddressBookNetwork.zcash,
        createdAtMs: 30,
      ),
      _contact(
        id: 'sol-1',
        label: 'Sol 1',
        network: AddressBookNetwork.solana,
        createdAtMs: 10,
      ),
    ]);
    final container = _container(repo);
    addTearDown(container.dispose);

    final state = await container.read(addressBookProvider.future);

    expect(state.contacts.map((contact) => contact.id), [
      'zec-1',
      'sol-1',
      'sol-2',
    ]);
  });

  test('adds trimmed contacts and persists the full list', () async {
    final repo = _FakeAddressBookRepository();
    final container = _container(repo);
    addTearDown(container.dispose);

    await container.read(addressBookProvider.future);

    final contact = await container
        .read(addressBookProvider.notifier)
        .addContact(
          label: ' Alice ',
          network: AddressBookNetwork.zcash,
          address: ' u1alice ',
          profilePictureId: 'pfp-02',
        );

    expect(contact.label, 'Alice');
    expect(contact.address, 'u1alice');
    expect(repo.savedLists, hasLength(1));
    expect(repo.savedLists.single.single.id, contact.id);
    expect(container.read(addressBookProvider).value?.contacts.single, contact);
  });

  test('waits for the initial load before adding contacts', () async {
    final repo = _DelayedAddressBookRepository();
    final container = _container(repo);
    addTearDown(container.dispose);

    container.read(addressBookProvider);
    final addFuture = container
        .read(addressBookProvider.notifier)
        .addContact(
          label: ' Alice ',
          network: AddressBookNetwork.zcash,
          address: ' u1alice ',
          profilePictureId: 'pfp-02',
        );
    await pumpEventQueue();

    expect(repo.savedLists, isEmpty);

    repo.complete([_contact(id: 'existing', label: 'Existing')]);
    final added = await addFuture;

    expect(repo.savedLists, hasLength(1));
    expect(repo.savedLists.single.map((contact) => contact.id), [
      'existing',
      added.id,
    ]);
    expect(container.read(addressBookProvider).value?.contacts, hasLength(2));
  });

  test(
    'reset drains accepted saves and blocks edits until the wipe finishes',
    () async {
      final repo = _FakeAddressBookRepository();
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(addressBookProvider.future);
      final book = container.read(addressBookProvider.notifier);
      final saving = Completer<void>();
      final finishSave = Completer<void>();
      repo.beforeSave = () {
        saving.complete();
        return finishSave.future;
      };
      final contact = _contact(id: 'old', label: 'Old');
      final write = book.importContacts([contact]);
      await saving.future;
      final wiping = Completer<void>();
      final finishWipe = Completer<void>();
      final reset = book.clearForWalletReset(() async {
        wiping.complete();
        await finishWipe.future;
        repo.contacts.clear();
      });
      await pumpEventQueue();
      expect(wiping.isCompleted, isFalse);
      await expectLater(book.removeContact('old'), throwsStateError);
      finishSave.complete();
      expect(await write, 1);
      await wiping.future;
      expect(repo.contacts.single.id, 'old');
      await expectLater(book.importContacts([contact]), throwsStateError);
      finishWipe.complete();
      await reset;
      expect(
        (await container.read(addressBookProvider.future)).contacts,
        isEmpty,
      );
      expect(repo.contacts, isEmpty);
    },
  );

  test('a failed save reports the error without blocking reset', () async {
    final repo = _FakeAddressBookRepository([_contact(id: 'old', label: 'Old')])
      ..beforeSave = () async => throw StateError('save failed');
    final container = _container(repo);
    addTearDown(container.dispose);
    final book = container.read(addressBookProvider.notifier);
    final edit = expectLater(book.removeContact('old'), throwsStateError);
    await book.clearForWalletReset(() async => repo.contacts.clear());
    await edit;
    expect(repo.contacts, isEmpty);
    expect(
      (await container.read(addressBookProvider.future)).contacts,
      isEmpty,
    );
  });

  test('a late initial read cannot restore contacts after reset', () async {
    final repo = _DelayedAddressBookRepository();
    final container = _container(repo);
    addTearDown(container.dispose);
    final sub = container.listen(addressBookProvider, (_, _) {});
    addTearDown(sub.close);
    await container
        .read(addressBookProvider.notifier)
        .clearForWalletReset(() async {});
    repo.complete([_contact(id: 'old', label: 'Old')]);
    await pumpEventQueue();
    expect(sub.read().requireValue.contacts, isEmpty);
  });

  test(
    'a failed wipe preserves the address book and allows edits again',
    () async {
      final repo = _FakeAddressBookRepository([
        _contact(id: 'old', label: 'Old'),
      ]);
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(addressBookProvider.future);
      final book = container.read(addressBookProvider.notifier);
      book.setQuery('Old');
      await expectLater(
        book.clearForWalletReset(() async => throw StateError('wipe failed')),
        throwsStateError,
      );
      final current = container.read(addressBookProvider).requireValue;
      expect(current.contacts.single.id, 'old');
      expect(current.query, 'Old');
      await book.removeContact('old');
      expect(repo.contacts, isEmpty);
    },
  );

  test('decodes malformed persisted payloads as an empty contact list', () {
    expect(
      SecureStorageAddressBookRepository.decodeContactsJson('{not-json'),
      isEmpty,
    );
    expect(
      SecureStorageAddressBookRepository.decodeContactsJson(
        '[{"id":"future","label":"Future","network":"futurechain","address":"0x1"}]',
      ),
      isEmpty,
    );
  });

  test('normalizes legacy contact profile picture ids on decode', () {
    final contacts = SecureStorageAddressBookRepository.decodeContactsJson(
      jsonEncode([
        {
          'id': 'alice',
          'label': 'Alice',
          'network': 'zec',
          'address': 'u1alice',
          'profilePictureId': 'samurai',
          'createdAtMs': 1,
          'updatedAtMs': 1,
        },
      ]),
    );

    expect(contacts, hasLength(1));
    expect(contacts.single.profilePictureId, 'pfp-03');
  });

  test(
    'stores contacts as secure-store JSON without an unlock session',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = AppSecureStore.instance;
      await store.deleteAll();
      store.clearSessionPassword();
      addTearDown(() async {
        await store.deleteAll();
        store.clearSessionPassword();
      });

      final repo = SecureStorageAddressBookRepository(store: store);
      final contact = _contact(id: 'alice', label: 'Alice');

      await repo.saveContacts([contact]);

      final raw = await store.readString(kAddressBookContactsKey);
      final decoded = jsonDecode(raw!) as List<dynamic>;
      expect(decoded.single, containsPair('id', 'alice'));

      store.clearSessionPassword();
      final restored = await repo.loadContacts();

      expect(restored, hasLength(1));
      expect(restored.single.id, 'alice');
    },
  );

  test('filters by label address and network', () async {
    final repo = _FakeAddressBookRepository([
      _contact(
        id: 'zec',
        label: 'Mike',
        address: 'u1mike',
        network: AddressBookNetwork.zcash,
      ),
      _contact(
        id: 'sol',
        label: 'Exchange',
        address: '43123sol',
        network: AddressBookNetwork.solana,
      ),
    ]);
    final container = _container(repo);
    addTearDown(container.dispose);

    await container.read(addressBookProvider.future);

    container.read(addressBookProvider.notifier).setQuery('solana');

    final state = container.read(addressBookProvider).value!;
    expect(state.filteredContacts.map((contact) => contact.id), ['sol']);
  });

  test('updates and removes contacts through persistence', () async {
    final repo = _FakeAddressBookRepository([
      _contact(id: 'zed', label: 'Zed'),
      _contact(id: 'bob', label: 'Bob'),
    ]);
    final container = _container(repo);
    addTearDown(container.dispose);

    await container.read(addressBookProvider.future);
    final notifier = container.read(addressBookProvider.notifier);

    await notifier.updateContact(
      'zed',
      label: 'Zed Sol',
      network: AddressBookNetwork.solana,
      address: 'solzed',
      profilePictureId: 'pfp-06',
    );
    await notifier.removeContact('bob');

    final contacts = container.read(addressBookProvider).value!.contacts;
    expect(contacts, hasLength(1));
    expect(contacts.single.id, 'zed');
    expect(contacts.single.network, AddressBookNetwork.solana);
    expect(contacts.single.profilePictureId, 'pfp-06');
    expect(repo.savedLists, hasLength(2));
  });

  test(
    'importContacts dedupes only case-insensitive address families',
    () async {
      const evmAddress = '0xAbC0000000000000000000000000000000000123';
      final repo = _FakeAddressBookRepository([
        _contact(
          id: 'eth-existing',
          label: 'ETH existing',
          network: AddressBookNetwork.ethereum,
          address: evmAddress,
        ),
        _contact(
          id: 'near-existing',
          label: 'NEAR existing',
          network: AddressBookNetwork.near,
          address: 'alice.near',
        ),
        _contact(
          id: 'zec-existing',
          label: 'ZEC existing',
          network: AddressBookNetwork.zcash,
          address: 'u1CaseSensitive',
        ),
        _contact(
          id: 'sol-existing',
          label: 'SOL existing',
          network: AddressBookNetwork.solana,
          address: 'So11111111111111111111111111111111111111112',
        ),
      ]);
      final container = _container(repo);
      addTearDown(container.dispose);

      await container.read(addressBookProvider.future);

      final added = await container
          .read(addressBookProvider.notifier)
          .importContacts([
            _contact(
              id: 'eth-duplicate',
              label: 'ETH duplicate',
              network: AddressBookNetwork.ethereum,
              address: evmAddress.toLowerCase(),
            ),
            _contact(
              id: 'near-duplicate',
              label: 'NEAR duplicate',
              network: AddressBookNetwork.near,
              address: 'ALICE.NEAR',
            ),
            _contact(
              id: 'zec-variant',
              label: 'ZEC variant',
              network: AddressBookNetwork.zcash,
              address: 'u1casesensitive',
            ),
            _contact(
              id: 'sol-variant',
              label: 'SOL variant',
              network: AddressBookNetwork.solana,
              address: 'so11111111111111111111111111111111111111112',
            ),
          ]);

      expect(added, 2);
      final labels = container
          .read(addressBookProvider)
          .value!
          .contacts
          .map((contact) => contact.label);
      expect(labels, containsAll(['ZEC variant', 'SOL variant']));
      expect(labels, isNot(contains('ETH duplicate')));
      expect(labels, isNot(contains('NEAR duplicate')));
      expect(repo.savedLists, hasLength(1));
    },
  );

  test('alreadyImportedContactIds uses the import dedupe key', () async {
    const evmAddress = '0xAbC0000000000000000000000000000000000123';
    final repo = _FakeAddressBookRepository([
      _contact(
        id: 'eth-existing',
        label: 'ETH existing',
        network: AddressBookNetwork.ethereum,
        address: evmAddress,
      ),
    ]);
    final container = _container(repo);
    addTearDown(container.dispose);

    await container.read(addressBookProvider.future);

    final alreadyImported = await container
        .read(addressBookProvider.notifier)
        .alreadyImportedContactIds([
          _contact(
            id: 'eth-duplicate',
            label: 'ETH duplicate',
            network: AddressBookNetwork.ethereum,
            address: evmAddress.toLowerCase(),
          ),
          _contact(
            id: 'near-new',
            label: 'NEAR new',
            network: AddressBookNetwork.near,
            address: 'alice.near',
          ),
        ]);

    expect(alreadyImported, {'eth-duplicate'});
  });
}

ProviderContainer _container(AddressBookRepository repo) {
  return ProviderContainer(
    overrides: [addressBookRepositoryProvider.overrideWithValue(repo)],
  );
}

AddressBookContact _contact({
  required String id,
  required String label,
  AddressBookNetwork network = AddressBookNetwork.zcash,
  String address = 'u1address',
  String profilePictureId = 'pfp-01',
  int createdAtMs = 0,
}) {
  return AddressBookContact(
    id: id,
    label: label,
    network: network,
    address: address,
    profilePictureId: profilePictureId,
    createdAtMs: createdAtMs,
    updatedAtMs: createdAtMs,
  );
}

class _FakeAddressBookRepository implements AddressBookRepository {
  _FakeAddressBookRepository([List<AddressBookContact> contacts = const []])
    : contacts = [...contacts];

  List<AddressBookContact> contacts;
  Future<void> Function()? beforeSave;
  final savedLists = <List<AddressBookContact>>[];

  @override
  Future<List<AddressBookContact>> loadContacts() async => contacts;

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {
    await beforeSave?.call();
    this.contacts = [...contacts];
    savedLists.add([...contacts]);
  }
}

class _DelayedAddressBookRepository implements AddressBookRepository {
  final _loadCompleter = Completer<List<AddressBookContact>>();
  var contacts = <AddressBookContact>[];
  final savedLists = <List<AddressBookContact>>[];

  void complete(List<AddressBookContact> contacts) {
    this.contacts = [...contacts];
    _loadCompleter.complete(this.contacts);
  }

  var _firstRead = true;

  @override
  Future<List<AddressBookContact>> loadContacts() async {
    if (!_firstRead) return const [];
    _firstRead = false;
    return _loadCompleter.future;
  }

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {
    this.contacts = [...contacts];
    savedLists.add([...contacts]);
  }
}
