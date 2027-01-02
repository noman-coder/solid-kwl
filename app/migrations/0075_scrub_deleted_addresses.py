"""Jo accounts pehle delete ho chuke hain un ke order notes se address wali lines hatao (privacy policy)."""
from django.db import migrations

PREFIXES = ('Address:', 'Address (changed):', 'Address (badla gaya):')


def scrub(apps, schema_editor):
    SaleOrder = apps.get_model('app', 'SaleOrder')
    # account delete hone par Customer aisa reh jata hai: naam 'Deleted User', phone / email khali
    rows = SaleOrder.objects.filter(customer__name='Deleted User', customer__contact_number__isnull=True,
                                    customer__email__isnull=True, notes__contains='Address')
    for pk, notes in list(rows.values_list('pk', 'notes')):
        kept = '\n'.join(line for line in notes.splitlines() if not line.startswith(PREFIXES))
        if kept != notes:
            SaleOrder.objects.filter(pk=pk).update(notes=kept)


class Migration(migrations.Migration):
    dependencies = [('app', '0074_parchiorder')]
    operations = [migrations.RunPython(scrub, migrations.RunPython.noop)]
