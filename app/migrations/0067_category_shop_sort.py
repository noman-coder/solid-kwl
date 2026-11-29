"""Category.shop_sort - shop home par category ki tarteeb (admin set kare).

SAFE / ADDITIVE: sirf 1 nayi nullable column (AddField). Koi table/column drop, rename ya
alter nahi; koi RunSQL/RunPython nahi. Purana data jyun ka tyun rehta hai (sab ki value NULL = auto order).
"""
from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ('app', '0066_customer_cart'),
    ]

    operations = [
        migrations.AddField(
            model_name='category',
            name='shop_sort',
            field=models.PositiveIntegerField(
                blank=True, db_index=True, null=True, verbose_name='Shop order',
                help_text="Shop home par ye category kis number par dikhe (1 = sab se oper). "
                          "Pehli 8 shop ke 3x3 grid mein aati hain, baqi 'See all' mein. Khali = khud-ba-khud (ziyada products wali pehle)."),
        ),
    ]
