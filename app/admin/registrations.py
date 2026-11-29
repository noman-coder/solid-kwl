"""Explicit `admin.site.register(...)` calls (these run after the site swap, so they go to the custom site)."""
from ..models import *
from django.contrib import admin
from django.contrib.auth.models import User, Group
from django.contrib.admin.models import LogEntry
from django.contrib.auth.admin import UserAdmin, GroupAdmin
from .auth_admin import LogEntryAdmin
from .catalog import InventoryAdmin, MonthlyClosingAdmin, StockBatchAdmin
from .core import CompanyInfoAdmin, LicenseAdmin, TrainingStepAdmin, TrainingTopicAdmin
from .purchasing import PurchaseAdmin, PurchaseItemAdmin, PurchaseRetrnAdmin, PurchaseRetrnItemAdmin
from .sales import CustomerAdmin, SaleAdmin, SaleItemAdmin, SaleRangeReportAdmin, SaleRetrnAdmin, SaleRetrnItemAdmin


# ============================================
# REGISTER ALL MODELS
# ============================================
admin.site.register(CompanyInfo, CompanyInfoAdmin)


admin.site.register(Brand)


@admin.action(description="AI se master category dobara chunein (manual wali bhi)")
def reclassify_categories(modeladmin, request, queryset):
    from ..category_ai import assign_master
    n = 0
    for c in queryset:
        if assign_master(c, force=True):
            n += 1
    modeladmin.message_user(request, f"{n} categories ko master mil gaya.")


@admin.action(description="Shop order: selected ko 1,2,3... number do (jis tarteeb mein list mein hain)")
def number_categories_in_order(modeladmin, request, queryset):
    from django.db.models import F
    from ..category_ai import clear_shop_category_cache
    rows = queryset.order_by(F('shop_sort').asc(nulls_last=True), 'name')
    for i, c in enumerate(rows, start=1):
        Category.objects.filter(pk=c.pk).update(shop_sort=i)
    clear_shop_category_cache()
    modeladmin.message_user(request, "Shop order set ho gaya.")


@admin.action(description="Shop order saaf karo (khud-ba-khud tarteeb)")
def clear_category_shop_order(modeladmin, request, queryset):
    from ..category_ai import clear_shop_category_cache
    queryset.update(shop_sort=None)
    clear_shop_category_cache()
    modeladmin.message_user(request, "Shop order saaf ho gaya.")


class CategoryAdmin(admin.ModelAdmin):
    # Shop order: 1 = sab se oper. Pehli 8 categories shop ke 3x3 grid mein, baqi 'See all' mein.
    list_display = ('name', 'shop_sort', 'master', 'master_source', 'min_margin_percent')
    list_editable = ('shop_sort',)
    list_filter = ('master', 'master_source')
    search_fields = ('name',)
    fields = ('name', 'shop_sort', 'master', 'min_margin_percent')
    actions = [reclassify_categories, number_categories_in_order, clear_category_shop_order]

    def get_ordering(self, request):
        from django.db.models import F
        return [F('shop_sort').asc(nulls_last=True), 'name']

    def save_model(self, request, obj, form, change):
        if 'master' in form.changed_data and obj.master_id:
            obj.master_source = 'manual'          # admin ka chuna hua AI kabhi nahi badlegi
        super().save_model(request, obj, form, change)

    def save_related(self, request, form, formsets, change):
        super().save_related(request, form, formsets, change)
        from ..category_ai import clear_shop_category_cache
        clear_shop_category_cache()

    def response_post_save_change(self, request, obj):
        from ..category_ai import clear_shop_category_cache
        clear_shop_category_cache()
        return super().response_post_save_change(request, obj)

    def changelist_view(self, request, extra_context=None):
        resp = super().changelist_view(request, extra_context)
        if request.method == 'POST' and '_save' in request.POST:      # list_editable se order badla
            from ..category_ai import clear_shop_category_cache
            clear_shop_category_cache()
        return resp


class MasterCategoryAdmin(admin.ModelAdmin):
    list_display = ('name', 'icon', 'sort_order', 'is_active')
    list_editable = ('icon', 'sort_order', 'is_active')
    search_fields = ('name',)


admin.site.register(MasterCategory, MasterCategoryAdmin)


admin.site.register(Category, CategoryAdmin)


admin.site.register(Types)


admin.site.register(Location)


admin.site.register(Unit)


admin.site.register(Purchase, PurchaseAdmin)


admin.site.register(Customer, CustomerAdmin)


admin.site.register(Sale, SaleAdmin)


admin.site.register(Inventory, InventoryAdmin)


admin.site.register(StockBatch, StockBatchAdmin)


admin.site.register(PurchaseItem, PurchaseItemAdmin)


admin.site.register(SaleItem, SaleItemAdmin)


admin.site.register(MonthlyClosing, MonthlyClosingAdmin)


admin.site.register(PurchaseRetrn, PurchaseRetrnAdmin)


admin.site.register(PurchaseRetrnItem, PurchaseRetrnItemAdmin)


admin.site.register(SaleRetrn, SaleRetrnAdmin)


admin.site.register(SaleRetrnItem, SaleRetrnItemAdmin)


admin.site.register(LogEntry, LogEntryAdmin)


admin.site.register(License, LicenseAdmin)


admin.site.register(User, UserAdmin)


admin.site.register(Group, GroupAdmin)


admin.site.register(TrainingStep, TrainingStepAdmin)


admin.site.register(TrainingTopic, TrainingTopicAdmin)


admin.site.register(SaleRangeReport, SaleRangeReportAdmin)
