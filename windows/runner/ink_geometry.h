#ifndef RUNNER_INK_GEOMETRY_H_
#define RUNNER_INK_GEOMETRY_H_

#include "ink_prediction.h"

namespace ink {
// Portable counterpart of lib/features/annotations/ink_geometry.dart. Geometry
// uses doubles until the Direct2D boundary, independent of DPI and sample rate.
struct Vec2 {
  double x, y;
  Vec2 operator+(Vec2 b) const { return {x + b.x, y + b.y}; }
  Vec2 operator-(Vec2 b) const { return {x - b.x, y - b.y}; }
  Vec2 operator*(double s) const { return {x * s, y * s}; }
  double Length() const { return std::hypot(x, y); }
};
struct CoordinateRect { double left, top, right, bottom; };
inline std::optional<Vec2> MapHimetric(Vec2 point, CoordinateRect device,
                                      CoordinateRect display) {
  const double dw = device.right - device.left, dh = device.bottom - device.top;
  const double sw = display.right - display.left, sh = display.bottom - display.top;
  if (!(dw > 0 && dh > 0 && sw > 0 && sh > 0)) return {};
  const Vec2 result{display.left + (point.x - device.left) * sw / dw,
                    display.top + (point.y - device.top) * sh / dh};
  if (!std::isfinite(result.x) || !std::isfinite(result.y)) return {};
  return result;
}

enum class PenType { fountain, ball, brush, highlighter };
struct Ribbon {
  std::vector<Vec2> left, right;
  double first_radius = 0, last_radius = 0;
};
class Geometry {
 public:
  Geometry(const StrokeView& points, const std::vector<double>& distances,
           size_t confirmed, double width, double sensitivity, double sharpness,
           PenType type)
      : points_(points), distances_(distances), confirmed_(confirmed), width_(width),
        sensitivity_(sensitivity), sharpness_(sharpness), type_(type) {}
  double Length() const { return distances_[confirmed_ - 1]; }
  double TaperLength() const { return width_ * 4; }
  size_t StableEnd() const {
    const size_t end = confirmed_ > 3 ? confirmed_ - 2 : 1;
    if (type_ != PenType::brush) return end;
    if (Length() < 2 * TaperLength()) return 1;
    size_t lo = 1, hi = end;
    while (lo < hi) {
      const size_t mid = (lo + hi) / 2;
      if (distances_[mid] < Length() - TaperLength()) lo = mid + 1;
      else hi = mid;
    }
    return lo;
  }
  double BaseWidth(size_t index) const {
    const double response = type_ == PenType::ball ? .3 : type_ == PenType::brush ? 1.3 :
      type_ == PenType::highlighter ? 0 : .8;
    const double pressure = 1 + (points_[index].pressure - .75) * 2 * sensitivity_ * response;
    double nib = 1;
    if (type_ == PenType::fountain && confirmed_ > 1) {
      const auto i = std::min(index, confirmed_ - 1);
      const auto a = Position(i == 0 ? 0 : i - 1);
      const auto b = Position(std::min(confirmed_ - 1, i + 1));
      nib = 1 - sharpness_ * .65 * std::abs(std::cos(std::atan2(b.y - a.y, b.x - a.x) - kPi / 4));
    } else if (type_ == PenType::ball) nib = 1 - sharpness_ * .2;
    return width_ * std::max(.08, pressure) * nib;
  }
  double Radius(double base, double distance) const {
    double nib = 1;
    if (type_ == PenType::brush && Length() > 0) {
      const double d = std::clamp(distance, 0.0, Length());
      const double edge = std::clamp(std::min(d, Length() - d) /
        std::min(TaperLength(), Length() / 2), 0.0, 1.0);
      nib = 1 - sharpness_ * .8 * (1 - edge * edge * (3 - 2 * edge));
    }
    return std::max(width_ * .04, base * nib / 2);
  }
  Ribbon Segment(size_t index) const {
    const auto a = Position(index - 1), b = Position(index);
    const auto start = index == 1 ? a : (Position(index - 2) + a) * .5;
    const bool last = index == points_.size() - 1;
    const auto end = last ? b : (a + b) * .5;
    const double aw = BaseWidth(index - 1), bw = BaseWidth(index);
    const double sw = index == 1 ? aw : (BaseWidth(index - 2) + aw) / 2;
    const double ew = last ? bw : (aw + bw) / 2;
    const double ad = Distance(index - 1), bd = Distance(index);
    const double sd = index == 1 ? ad : (Distance(index - 2) + ad) / 2;
    const double ed = last ? bd : (ad + bd) / 2;
    const int steps = static_cast<int>(std::clamp(std::ceil(
      ((a - start).Length() + (end - a).Length()) / (width_ * .25)), 2.0, 128.0));
    Ribbon result;
    result.left.reserve(steps + 1); result.right.reserve(steps + 1);
    for (int j = 0; j <= steps; ++j) {
      const double t = static_cast<double>(j) / steps, u = 1 - t;
      const auto center = start * (u * u) + a * (2 * u * t) + end * (t * t);
      auto tangent = (a - start) * u + (end - a) * t;
      if (tangent.Length() < 1e-8) tangent = end - start;
      const auto normal = tangent.Length() < 1e-8 ? Vec2{0, -1} :
        Vec2{tangent.y, -tangent.x} * (1 / tangent.Length());
      const double radius = Radius(sw * u * u + aw * 2 * u * t + ew * t * t,
        sd * u * u + ad * 2 * u * t + ed * t * t);
      if (j == 0) result.first_radius = radius;
      result.last_radius = radius;
      result.left.push_back(center + normal * radius);
      result.right.push_back(center - normal * radius);
    }
    return result;
  }
 private:
  static constexpr double kPi = 3.141592653589793;
  Vec2 Position(size_t i) const { return {points_[i].x, points_[i].y}; }
  double Distance(size_t i) const {
    if (i < distances_.size()) return distances_[i];
    double distance = distances_.back();
    for (size_t j = distances_.size(); j <= i; ++j)
      distance += (Position(j) - Position(j - 1)).Length();
    return distance;
  }
  const StrokeView& points_;
  const std::vector<double>& distances_;
  size_t confirmed_;
  double width_, sensitivity_, sharpness_;
  PenType type_;
};
}  // namespace ink
#endif
