#import <CoreGraphics/CoreGraphics.h>

static inline CGRect IPSFullVideoRegion(void) {
    return CGRectMake(0, 0, 1, 1);
}

static inline BOOL IPSRegionsMatch(CGRect first, CGRect second) {
    const CGFloat tolerance = 1.0 / 65535.0;
    return fabs(first.origin.x - second.origin.x) <= tolerance &&
           fabs(first.origin.y - second.origin.y) <= tolerance &&
           fabs(first.size.width - second.size.width) <= tolerance &&
           fabs(first.size.height - second.size.height) <= tolerance;
}

// The region uses normalized video coordinates, with the origin at the upper left.
static inline CGRect IPSFitVideoRegion(CGRect bounds, CGSize video, CGRect region) {
    CGFloat width = video.width * region.size.width;
    CGFloat height = video.height * region.size.height;
    if (width <= 0 || height <= 0 || CGRectIsEmpty(bounds)) return CGRectZero;
    CGFloat scale = MIN(bounds.size.width / width, bounds.size.height / height);
    CGSize size = CGSizeMake(width * scale, height * scale);
    return CGRectMake(CGRectGetMidX(bounds) - size.width / 2,
                      CGRectGetMidY(bounds) - size.height / 2, size.width, size.height);
}

static inline CGPoint IPSSourcePoint(CGPoint point, CGRect viewport, CGRect region) {
    if (CGRectIsEmpty(viewport)) return region.origin;
    CGFloat x = (point.x - viewport.origin.x) / viewport.size.width;
    CGFloat y = (point.y - viewport.origin.y) / viewport.size.height;
    return CGPointMake(region.origin.x + MAX(0, MIN(1, x)) * region.size.width,
                       region.origin.y + MAX(0, MIN(1, y)) * region.size.height);
}

static inline CGRect IPSProjectSourceRect(CGRect rect, CGRect viewport, CGRect region) {
    CGFloat xScale = viewport.size.width / region.size.width;
    CGFloat yScale = viewport.size.height / region.size.height;
    return CGRectMake(viewport.origin.x + (rect.origin.x - region.origin.x) * xScale,
                      viewport.origin.y + (rect.origin.y - region.origin.y) * yScale,
                      rect.size.width * xScale, rect.size.height * yScale);
}
