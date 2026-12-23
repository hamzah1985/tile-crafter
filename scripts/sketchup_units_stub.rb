# Minimal host boundary for ordinary Ruby tests. Native parser/formatter
# acceptance is run separately inside SketchUp; these stubs do not test parsing.
class String
  def to_l
    match = strip.match(/\A([+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?)\s*(in|ft|mm|cm|m|yd)?\z/i)
    raise ArgumentError, "Invalid length" unless match
    number = Float(match[1])
    case match[2]
    when "in" then number.inch
    when "ft" then number.feet
    when "cm" then number.cm
    when "m" then number.m
    when "yd" then (number * 3).feet
    else number.mm
    end
  end
end
