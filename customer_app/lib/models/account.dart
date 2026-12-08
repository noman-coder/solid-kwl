import '../utils.dart';
import 'customer.dart';

/// Parts of the server's `profile/` and `addresses/` responses (Phase C15).

/// Profile screen data: customer + gender / date of birth.
class ProfileData {
  final Customer customer;
  final String gender; // male / female / other / empty
  final String dateOfBirth; // YYYY-MM-DD or empty
  final int addressesCount;
  final bool locationSet;

  const ProfileData({
    required this.customer,
    required this.gender,
    required this.dateOfBirth,
    required this.addressesCount,
    required this.locationSet,
  });

  factory ProfileData.fromJson(Map<String, dynamic> j) => ProfileData(
        customer: Customer.fromJson(j),
        gender: s(j['gender']),
        dateOfBirth: s(j['date_of_birth']),
        addressesCount: toI(j['addresses_count']),
        locationSet: toB(j['location_set']),
      );
}

/// One saved address.
class SavedAddress {
  final int id;
  final String type; // home / office / other
  final String fullName;
  final String phone;
  final String alternatePhone;
  final String line1;
  final String line2;
  final String city;
  final String postalCode;
  final String landmark;
  final bool isDefault;
  final String fullAddress;

  const SavedAddress({
    required this.id,
    required this.type,
    required this.fullName,
    required this.phone,
    required this.alternatePhone,
    required this.line1,
    required this.line2,
    required this.city,
    required this.postalCode,
    required this.landmark,
    required this.isDefault,
    required this.fullAddress,
  });

  factory SavedAddress.fromJson(Map<String, dynamic> j) => SavedAddress(
        id: toI(j['id']),
        type: s(j['type']),
        fullName: s(j['full_name']),
        phone: s(j['phone']),
        alternatePhone: s(j['alternate_phone']),
        line1: s(j['address_line_1']),
        line2: s(j['address_line_2']),
        city: s(j['city']),
        postalCode: s(j['postal_code']),
        landmark: s(j['landmark']),
        isDefault: toB(j['is_default']),
        fullAddress: s(j['full_address']),
      );

  String get typeLabel => type == 'office' ? 'Office' : (type == 'other' ? 'Other' : 'Home');
}

class AddressListData {
  final List<SavedAddress> addresses;
  final int max;
  final String message;

  const AddressListData({required this.addresses, required this.max, required this.message});

  factory AddressListData.fromJson(Map<String, dynamic> j) => AddressListData(
        addresses: listOfMaps(j['addresses']).map(SavedAddress.fromJson).toList(),
        max: toI(j['max'], 10),
        message: s(j['message']),
      );

  bool get canAdd => addresses.length < max;
}
