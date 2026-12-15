-- Product photos: public bucket, small images only.
update storage.buckets
   set file_size_limit = 3145728,  -- 3 MB
       allowed_mime_types = array['image/jpeg','image/png','image/webp']
 where id = 'product-images';

-- Payment receipts: private bucket, photos or PDFs, 5 MB.
update storage.buckets
   set file_size_limit = 5242880,  -- 5 MB
       allowed_mime_types = array['image/jpeg','image/png','image/webp','application/pdf']
 where id = 'receipt-uploads';
