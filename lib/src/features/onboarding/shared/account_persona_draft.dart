import 'dart:math';

import 'package:flutter/widgets.dart';

import '../create/account_persona_generator.dart';

/// Immutable, in-memory personalisation carried between setup screens.
class AccountPersona {
  const AccountPersona({required this.name, required this.profilePictureId});

  factory AccountPersona.generate({Random? random}) {
    final suggestion = generateAccountPersona(random: random);
    return AccountPersona(
      name: suggestion.name,
      profilePictureId: suggestion.profilePictureId,
    );
  }

  final String name;
  final String profilePictureId;
}

/// Editable name and picture shared by desktop and mobile account setup.
/// Submission and interrupted-setup protection remain with the owning screen.
class AccountPersonaDraft {
  AccountPersonaDraft({
    Random? random,
    AccountPersona? initialPersona,
    String? initialName,
  }) {
    if (initialPersona == null) {
      randomise(random: random);
      if (initialName != null) nameController.text = initialName;
    } else {
      profilePictureId = initialPersona.profilePictureId;
      nameController.text = initialPersona.name;
    }
  }

  final nameController = TextEditingController();
  late String profilePictureId;

  void randomise({Random? random}) {
    final suggestion = generateAccountPersona(random: random);
    // Controller listeners must observe the matching picture with the new name.
    profilePictureId = suggestion.profilePictureId;
    nameController.value = TextEditingValue(
      text: suggestion.name,
      selection: TextSelection.collapsed(offset: suggestion.name.length),
    );
  }

  void dispose() => nameController.dispose();
}
