from types import SimpleNamespace

from django.test import SimpleTestCase

from app.customer.views_stores import store_reaches


def store(lat=None, lng=None, city='Khanewal', areas=''):
    return SimpleNamespace(latitude=lat, longitude=lng, has_location=lat is not None,
                           city=city, delivery_areas=areas)


class StoreRadiusTests(SimpleTestCase):
    here = (30.3000, 71.9300)

    def test_near_store_shows_even_if_area_differs(self):
        self.assertTrue(store_reaches(store(30.35, 71.93, areas='Model Town'), 'Civil Lines', self.here))

    def test_far_store_hidden(self):
        self.assertFalse(store_reaches(store(30.45, 71.93), '', self.here))

    def test_store_without_location_shows_to_everyone(self):
        self.assertTrue(store_reaches(store(city='Lahore'), 'Khanewal', self.here))

    def test_customer_without_location_sees_all_stores(self):
        self.assertTrue(store_reaches(store(31.50, 74.30, city='Lahore'), 'Khanewal', None))
