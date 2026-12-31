"""Admin: vendor portal (vendor accounts + vendor product approvals)."""
import tempfile
import zipfile

from ..models import *
from django.contrib import admin, messages
from django.core.exceptions import PermissionDenied
from django.http import FileResponse
from django.shortcuts import get_object_or_404, redirect
from django.urls import path, reverse
from django.utils.html import format_html
from django.utils.text import slugify
from django.utils.timezone import localdate, now


@admin.register(StoreCategory, site=admin.site)
class StoreCategoryAdmin(admin.ModelAdmin):
    list_display = ('icon', 'name', 'sort_order', 'is_active', 'store_count')
    list_display_links = ('icon', 'name')
    list_editable = ('sort_order', 'is_active')
    search_fields = ('name',)

    @admin.display(description='Stores')
    def store_count(self, obj):
        return obj.stores.count()


@admin.register(DeliveryArea, site=admin.site)
class DeliveryAreaAdmin(admin.ModelAdmin):
    list_display = ('name', 'city', 'sort_order', 'is_active')
    list_editable = ('sort_order', 'is_active')
    list_filter = ('city', 'is_active')
    search_fields = ('name', 'city')
    actions = ['bulk_note']

    @admin.action(description='Tip: ek saath bohat areas ke liye "Add" mein ek ek karke ya shell se import karein')
    def bulk_note(self, request, queryset):
        messages.info(request, 'Bulk import ke liye: python manage.py import_areas file.csv (city,area)')


@admin.register(VendorProfile, site=admin.site)
class VendorProfileAdmin(admin.ModelAdmin):
    list_display = ('business_name', 'qr_code', 'vendor', 'user', 'city', 'store_category', 'is_approved', 'location_verified', 'store_status', 'created_at', 'last_login_at')
    list_filter = ('is_approved', 'location_verified', 'store_status', 'store_category', 'city')
    search_fields = ('business_name', 'vendor__name', 'vendor__contact_number', 'user__email')
    readonly_fields = ('vendor', 'user', 'approved_at', 'last_login_at', 'created_at',
                       'latitude', 'longitude', 'location_accuracy_m', 'location_consent_at', 'location_verified_at')
    actions = ['approve_accounts', 'suspend_accounts', 'remove_location_verification']

    def get_urls(self):
        extra = [
            path('qr-all.zip', self.admin_site.admin_view(self.qr_zip), name='app_vendorprofile_qr_zip'),
            path('<int:pk>/qr.png', self.admin_site.admin_view(self.qr_png), name='app_vendorprofile_qr'),
        ]
        return extra + super().get_urls()

    def qr_png(self, request, pk):
        from ..customer.views_vendor_portal import store_qr_response
        if not self.has_view_permission(request):
            raise PermissionDenied
        profile = get_object_or_404(VendorProfile, pk=pk, is_approved=True)
        return store_qr_response(profile, request.GET.get('download') == '1')

    def qr_zip(self, request):
        """Tamam approved stores ke QR posters ek ZIP mein."""
        from ..customer import store_qr
        if not self.has_view_permission(request):
            raise PermissionDenied
        stores = VendorProfile.objects.filter(is_approved=True).order_by('pk')
        if not stores:
            self.message_user(request, 'Abhi koi approved store nahi.', messages.WARNING)
            return redirect('admin:app_vendorprofile_changelist')
        tmp = tempfile.SpooledTemporaryFile(max_size=20 * 1024 * 1024)
        with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_STORED) as z:   # PNG pehle se compressed hai
            for profile in stores.iterator():
                name = slugify(profile.business_name) or 'store'
                z.writestr(f'{name}-{profile.pk}-qr.png', store_qr.poster_png(profile))
        tmp.seek(0)
        resp = FileResponse(tmp, as_attachment=True, filename=f'store-qr-{localdate():%Y-%m-%d}.zip',
                            content_type='application/zip')
        resp['Cache-Control'] = 'private, no-store'
        return resp

    @admin.display(description='QR')
    def qr_code(self, obj):
        if not obj.is_approved:
            return '-'
        url = reverse('admin:app_vendorprofile_qr', args=[obj.pk])
        return format_html('<a href="{}" target="_blank">View</a> | <a href="{}?download=1">PNG</a>', url, url)

    @admin.action(description='Approve selected vendors')
    def approve_accounts(self, request, queryset):
        n = queryset.filter(is_approved=False).update(is_approved=True, approved_at=now())
        self.message_user(request, f'{n} vendor(s) approved.', messages.SUCCESS)

    @admin.action(description='Location verification hatao (blue tick + saved location delete)')
    def remove_location_verification(self, request, queryset):
        n = queryset.update(location_verified=False, latitude=None, longitude=None,
                            location_accuracy_m=None, location_consent_at=None, location_verified_at=None)
        self.message_user(request, f'{n} vendor(s) ki location verification hata di gayi.', messages.WARNING)

    @admin.action(description='Suspend selected vendors (aur unke products shop se hatao)')
    def suspend_accounts(self, request, queryset):
        vendor_ids = list(queryset.values_list('vendor_id', flat=True))
        queryset.update(is_approved=False)
        hidden = Product.objects.filter(vendor_id__in=vendor_ids).update(is_active=False)
        self.message_user(
            request, f'{len(vendor_ids)} vendor(s) suspended, {hidden} product(s) hidden.',
            messages.WARNING
        )


@admin.register(VendorSubmission, site=admin.site)
class VendorSubmissionAdmin(admin.ModelAdmin):
    """Vendors ke products: review, approve ya reject."""
    list_display = ('name', 'vendor', 'category', 'price', 'approval_status', 'is_active', 'created_at')
    list_filter = ('approval_status', 'vendor', 'category')
    search_fields = ('name', 'vendor__name', 'barcode')
    actions = ['approve_products', 'reject_products']
    fields = ('name', 'description', 'vendor', 'category', 'brand', 'unit', 'image',
              'original_price', 'discount_percentage', 'price', 'approval_status',
              'rejection_reason', 'is_active')
    # Sirf approval wale fields badal sakte hain (image dobara process na ho).
    readonly_fields = ('name', 'description', 'vendor', 'category', 'brand', 'unit', 'image',
                       'original_price', 'discount_percentage', 'price', 'is_active')

    def get_queryset(self, request):
        return super().get_queryset(request).filter(vendor__isnull=False).select_related('vendor', 'category')

    def has_add_permission(self, request):
        return False

    def save_model(self, request, obj, form, change):
        obj._image_processed = True  # Product.save() ka image API call skip
        if obj.approval_status == 'approved':
            if 'approval_status' in form.changed_data:
                obj.is_active = True
            obj.rejection_reason = ''
        else:
            obj.is_active = False
        super().save_model(request, obj, form, change)

    @admin.action(description='Approve selected products (shop par live karo)')
    def approve_products(self, request, queryset):
        n = queryset.exclude(approval_status='approved').update(
            approval_status='approved', is_active=True, rejection_reason='')
        self.message_user(request, f'{n} product(s) approved aur shop par live.', messages.SUCCESS)

    @admin.action(description='Reject selected products')
    def reject_products(self, request, queryset):
        n = queryset.update(
            approval_status='rejected', is_active=False,
            rejection_reason='Listing guidelines par poora nahi utarta. Edit karke dobara bhejein.')
        self.message_user(request, f'{n} product(s) rejected.', messages.WARNING)


@admin.register(ShopBanner, site=admin.site)
class ShopBannerAdmin(admin.ModelAdmin):
    """Stores page ke upar wale promo banners: upload, order, on/off, date range."""
    list_display = ('preview', 'title', 'store', 'is_active', 'sort_order', 'starts_on', 'ends_on')
    list_display_links = ('preview', 'title')
    list_editable = ('is_active', 'sort_order')
    list_filter = ('is_active', 'store')
    search_fields = ('title', 'store__business_name')
    fields = ('title', 'image', 'store', 'link_url', 'is_active', 'sort_order', 'starts_on', 'ends_on')

    @admin.display(description='Banner')
    def preview(self, obj):
        if not obj.image:
            return '-'
        return format_html('<img src="{}" style="height:48px;border-radius:6px;">', obj.image.url)


@admin.register(ShopWishlist, site=admin.site)
class ShopWishlistAdmin(admin.ModelAdmin):
    """Customers ke Favorites (sirf dekhne ke liye): kaun sa product kitne logon ne save kiya."""
    list_display = ('product', 'customer', 'created_at')
    search_fields = ('product__name', 'customer__name')
    date_hierarchy = 'created_at'
    readonly_fields = ('customer', 'product', 'created_at')

    def has_add_permission(self, request):
        return False


@admin.register(Coupon, site=admin.site)
class CouponAdmin(admin.ModelAdmin):
    list_display = ('code', 'title', 'vendor', 'short_label', 'min_order', 'status', 'used', 'is_active', 'valid_until')
    list_filter = ('is_active', 'discount_type', 'first_order_only', 'vendor')
    search_fields = ('code', 'title', 'vendor__name')
    list_editable = ('is_active',)
    autocomplete_fields = ()
    readonly_fields = ('created_by', 'created_at')
    actions = ['pause_coupons', 'resume_coupons']

    @admin.display(description='Used')
    def used(self, obj):
        return obj.used_count

    def save_model(self, request, obj, form, change):
        if not change and not obj.created_by_id:
            obj.created_by = request.user
        super().save_model(request, obj, form, change)

    @admin.action(description='Selected coupons band karein')
    def pause_coupons(self, request, queryset):
        messages.success(request, f'{queryset.update(is_active=False)} coupon(s) band kiye')

    @admin.action(description='Selected coupons chalu karein')
    def resume_coupons(self, request, queryset):
        messages.success(request, f'{queryset.update(is_active=True)} coupon(s) chalu kiye')


@admin.register(CouponRedemption, site=admin.site)
class CouponRedemptionAdmin(admin.ModelAdmin):
    list_display = ('coupon', 'customer', 'sale_order', 'discount_amount', 'delivery_waived', 'funded_by', 'created_at')
    list_filter = ('funded_by', 'coupon')
    search_fields = ('coupon__code', 'customer__name', 'sale_order__order_no')
    readonly_fields = ('coupon', 'customer', 'sale_order', 'discount_amount', 'delivery_waived', 'funded_by', 'created_at')

    def has_add_permission(self, request):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(FavoriteStore, site=admin.site)
class FavoriteStoreAdmin(admin.ModelAdmin):
    list_display = ('customer', 'store', 'created_at')
    search_fields = ('customer__name', 'store__business_name')
